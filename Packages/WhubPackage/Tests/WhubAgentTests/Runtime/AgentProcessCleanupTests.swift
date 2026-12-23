import Foundation
import Testing
@testable import WhubAgent

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite @MainActor
struct AgentProcessCleanupTests {
    // PROC-F-001：AgentProcess.stop()は起動した子プロセスと配下の孫プロセスを含むプロセスグループ全体へSIGTERMを送り、親・孫とも終了させる。
    @Test(.timeLimit(.minutes(1)))
    func stopsParentAndGrandchildWithSIGTERM() async throws {
        let (process, pids) = try await startShellWithGrandchild(
            script: #"sleep 60 & echo "$$ $!"; wait"#
        )
        defer { cleanup(process: process, pids: pids) }

        let group = getpgid(pids.parent)
        #expect(group == pids.parent)
        #expect(getpgid(pids.grandchild) == group)
        #expect(group != getpgrp())
        #expect(isProcessAlive(pids.parent))
        #expect(isProcessAlive(pids.grandchild))

        process.stop()

        // PROC-F-001 基準：既定猶予（5秒）を待たずSIGTERMで親・孫とも終了する。
        let terminated = await waitUntil(timeout: .seconds(2)) {
            !isProcessAlive(pids.parent) && !isProcessAlive(pids.grandchild)
        }
        #expect(terminated)
    }

    // PROC-F-002：SIGTERMを無視して残存するプロセスがある場合、猶予時間（既定5秒）経過後にプロセスグループ全体へSIGKILLを送り、親・孫とも確実に終了させる。
    @Test(.timeLimit(.minutes(1)))
    func forceKillsProcessGroupAfterGracePeriodWhenIgnoringSIGTERM() async throws {
        // PROC-F-002 基準：SIGTERM後の既定猶予時間は5秒である。
        #expect(AgentProcess.defaultTerminationGracePeriod == .seconds(5))

        let (process, pids) = try await startShellWithGrandchild(
            script: #"trap '' TERM; sleep 60 & echo "$$ $!"; wait"#,
            terminationGracePeriod: .milliseconds(200)
        )
        defer { cleanup(process: process, pids: pids) }

        process.stop()
        try await Task.sleep(for: .milliseconds(80))

        // PROC-F-002 基準：猶予時間経過前はSIGTERM無視の親・孫プロセスが即座にSIGKILLされず残存する。
        #expect(isProcessAlive(pids.parent))
        #expect(isProcessAlive(pids.grandchild))

        // PROC-F-002 基準：猶予時間経過後にプロセスグループ全体へSIGKILLが送られ、親・孫とも終了する。
        let killed = await waitUntil(timeout: .seconds(2)) {
            !isProcessAlive(pids.parent) && !isProcessAlive(pids.grandchild)
        }
        #expect(killed)
    }

    private func startShellWithGrandchild(
        script: String,
        terminationGracePeriod: Duration = AgentProcess.defaultTerminationGracePeriod
    ) async throws -> (process: AgentProcess, pids: (parent: pid_t, grandchild: pid_t)) {
        let process = AgentProcess(
            .init(name: "test-sh", executableName: "sh", executable: "/bin/sh", arguments: ["-c", script]),
            terminationGracePeriod: terminationGracePeriod
        )
        var reported: (parent: pid_t, grandchild: pid_t)?
        process.onLine = { data in
            let fields = String(decoding: data, as: UTF8.self).split(separator: " ")
            if fields.count == 2, let parent = pid_t(fields[0]), let grandchild = pid_t(fields[1]) {
                reported = (parent, grandchild)
            }
        }
        try await process.start(directory: FileManager.default.temporaryDirectory)
        let ready = await waitUntil(timeout: .seconds(2)) { reported != nil }
        #expect(ready)
        guard let pids = reported else {
            process.stop()
            throw AgentError(.adapterFailed, "テスト用子・孫プロセスのPIDを取得できませんでした。")
        }
        return (process, pids)
    }

    private func cleanup(process: AgentProcess, pids: (parent: pid_t, grandchild: pid_t)) {
        process.stop()
        if pids.grandchild > 0 { _ = kill(pids.grandchild, SIGKILL) }
        if pids.parent > 0 { _ = kill(pids.parent, SIGKILL) }
    }

    private func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }
}

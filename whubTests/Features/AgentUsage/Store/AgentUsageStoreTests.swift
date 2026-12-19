import Foundation
import Testing
@testable import WhubAgent
@testable import whub

// AU-F-008：ローカル・リモートのどちらのAgentBookセッションでも、初回から応答が完了するたびに該当サービスだけを再取得する。
// AU-F-009：ローカル・リモートとも実行中の追送では取得せず、2回追送しても応答が1回完了したときの取得は1回だけになる。
// AU-F-010：ローカル・リモートのどちらでも会話を中断すると、実行が終了した時点で該当サービスだけを再取得する。
// AU-F-011：ローカル・リモートのどちらでも会話の実行が失敗で終わると、該当サービスだけを再取得する。
// AU-F-015：更新に失敗しても、該当サービスの前回の残量と最終取得日時を保持する。
// AU-F-024：リモートセッションの利用枠も、このMacのCLIだけで取得し、同じサービスのローカル会話と共通の残量を更新する。
// AU-N-001：利用枠を非同期で取得し、取得の応答待ちや失敗が進行中の会話を止めない。
// AU-N-003：取得の成功・失敗にかかわらず、取得後にUsage専用のプロセスが常駐しない。
// 未作成：AU-F-024
// 未検証：AU-F-008〜AU-F-011のリモート経路とCodex以外。
// 実機確認：AU-F-024はリモートで応答が完了したときの取得先とToolbarの残量を確認する。
// 実機確認：AU-N-003は取得終了後のプロセスも確認する。
@Suite @MainActor
struct AgentUsageStoreTests {
    // AU-F-007：起動時は会話を送らなくても、このMacの4サービスの利用枠を順に取得する。
    // AU-N-002：1サービスの利用枠を取得できなくても、他のサービスの取得は継続する。
    @Test(arguments: [false, true])
    func loadsAllUsageSequentiallyOnStartup(codexFails: Bool) async throws {
        try await withUsageCLI(codexUsageCLI(), name: "codex") { codex in
            try await withUsageCLI(claudeUsageCLI(), name: "claude") { claude in
                try await withUsageCLI(agyUsageCLI(), name: "agy") { agy in
                    try await withUsageCLI(copilotUsageCLI(), name: "copilot") { copilot in
                        let store = AgentUsageStore(codex: CodexUsageAdapter(executable: codex),
                                                    claudeCode: ClaudeCodeUsageAdapter(executable: claude),
                                                    antigravity: AntigravityUsageAdapter(executable: agy),
                                                    copilot: CopilotUsageAdapter(executable: copilot))
                        let trace = UsageCLIControls(executable: codex)
                        try trace.shareStartupTrace(with: claude, agy, copilot)
                        if codexFails { try trace.failNextRequest() }
                        await store.loadOnStartup()

                        // AU-F-007 基準：前のサービスが応答してから、次のサービスの取得が1度だけ始まる。
                        #expect(try trace.startupEvents() == [
                            "codex:start", "codex:response", "claude:start", "claude:response",
                            "agy:start", "agy:response", "copilot:start", "copilot:response"
                        ])
                        // AU-N-002 基準：Codexが失敗しても後続の3サービスの利用枠を保持する。
                        #expect((store.usage(for: .codex) == nil) == codexFails)
                        #expect(store.usage(for: .claudeCode)?.limits.map(\.remainingPercent) == UsageCLITestData.claudeRemaining)
                        #expect(store.usage(for: .antigravity)?.limits.map(\.remainingPercent) == UsageCLITestData.agyRemaining)
                        #expect(store.usage(for: .copilot)?.limits.first?.remainingPercent == UsageCLITestData.copilotRemaining)
                    }
                }
            }
        }
    }

    // AU-F-012：取得済みの枠のリセット時刻が来ると、次の会話を待たずに該当サービスだけを再取得する。
    // AU-F-014：会話の終了もリセットもない間は、5分経過しただけでは再取得しない。
    @Test func refreshesOnlyTheServiceWhoseLimitResets() async throws {
        let reset = Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset)
        let clock = UsageResetTestClock(now: reset.addingTimeInterval(-600))
        defer { clock.stop() }

        try await withUsageCLI(codexUsageCLI(refreshedFiveHourUsed: 0)) { codex in
            try await withUsageCLI(claudeUsageCLI(resetOffset: 600)) { claude in
                let store = AgentUsageStore(codex: CodexUsageAdapter(executable: codex),
                                            claudeCode: ClaudeCodeUsageAdapter(executable: claude),
                                            now: { clock.now }, sleepUntil: clock.sleep)
                let codexRequests = UsageCLIControls(executable: codex)
                let claudeRequests = UsageCLIControls(executable: claude)
                await store.loadOnStartup()
                try #require(AgentUsageIndicator(usage: store.codexUsage).bars.map(\.remainingPercent) == UsageCLITestData.remaining)

                // AU-F-014 基準：5分経過しても、取得は起動時の1回ずつに留まる。
                try #require(await testEventually { clock.nextWake == reset })
                clock.advance(to: reset.addingTimeInterval(-300))
                #expect(codexRequests.requestPIDs.count == 1)
                #expect(claudeRequests.requestPIDs.count == 1)

                // AU-F-012 基準：リセット時刻にCodexだけを再取得し、残量が100%に戻る。
                clock.advance(to: reset)
                try #require(await testEventually {
                    AgentUsageIndicator(usage: store.codexUsage).bars.map(\.remainingPercent) == [100, 60]
                })
                #expect(codexRequests.requestPIDs.count == 2)
                #expect(claudeRequests.requestPIDs.count == 1)
            }
        }
    }

    @Test(arguments: [WhubAgent.AgentExecutionStatus.completed, .interrupted, .failed])
    func refreshesCodexAfterLocalResponseEnds(status: WhubAgent.AgentExecutionStatus) async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let backend = TestAgentSession()
            let tab = AgentBookTabStore(kind: .codex, target: testAgentTarget(backend), usageStore: usage)
            defer { tab.disconnect() }
            let controls = UsageCLIControls(executable: executable)

            await tab.store.connect(directory: "/project")
            try #require(tab.store.isConnected)
            for expectedCount in 1...UsageCLITestData.turns {
                await tab.store.send([.text("Work")])
                try #require(tab.store.isBusy)
                for _ in 0..<UsageCLITestData.followUps {
                    #expect(await tab.store.sendAdditionalInput([.text("Follow-up")]))
                }
                // AU-F-009 基準：実行中の通常送信・追送では利用枠を取得しない。
                #expect(controls.requestPIDs.count == expectedCount - 1)
                let previous = usage.codexUsage
                switch status {
                case .completed: backend.emit(.completed)
                case .interrupted:
                    await tab.store.interrupt()
                    backend.emit(.interrupted)
                case .failed: backend.emit(.failed("fixture failure"))
                case .running: Issue.record("Expected a terminal state")
                }
                // AU-F-008・010・011 基準：各終了後に1回取得し、表示する残量が更新される。
                try #require(await testEventually { usage.codexUsage != previous })
                #expect(controls.requestPIDs.count == expectedCount)
                #expect(AgentUsageIndicator(usage: usage.codexUsage).bars.map(\.remainingPercent) == UsageCLITestData.remaining)
            }
        }
    }

    @Test func failedRefreshPreservesLastSuccessfulUsageAndMarksItStale() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let controls = UsageCLIControls(executable: executable)
            await usage.loadOnStartup()
            let initial = try #require(usage.codexUsage)
            #expect(!usage.isCodexUsageStale)

            try controls.failNextRequest()
            usage.refreshAfterResponse(from: .codex)

            // AU-F-015 基準：取得失敗が確定しても、残量と最終取得日時を保持する。
            try #require(await testEventually { usage.isCodexUsageStale })
            #expect(usage.codexUsage == initial)
        }
    }

    @Test func conversationContinuesWhileUsageIsPendingAndAfterItFails() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let controls = UsageCLIControls(executable: executable)
            let backend = TestAgentSession()
            let tab = AgentBookTabStore(kind: .codex, target: testAgentTarget(backend), usageStore: usage)
            defer { tab.disconnect() }
            await tab.store.connect(directory: "/project")
            try #require(tab.store.isConnected)

            await usage.loadOnStartup()
            try #require(usage.codexUsage != nil)
            let startupRequests = controls.requestPIDs.count
            try controls.holdNextRequest()
            defer { try? controls.releaseRequest() }
            try controls.failNextRequest()
            await tab.store.send([.text("First turn")])
            backend.emit(.completed)
            try #require(await testEventually { controls.requestPIDs.count > startupRequests })

            // AU-N-001 基準：取得が保留中でも会話を開始でき、失敗後に同じ会話を完了できる。
            await tab.store.send([.text("While usage waits")])
            try #require(tab.store.isBusy)
            try controls.releaseRequest()
            try #require(await testEventually { usage.isCodexUsageStale })
            #expect(tab.store.isBusy)
            backend.emit(.completed)
            try #require(await testEventually { tab.store.exchanges.last?.status == .completed })
            try #require(await testEventually { !usage.isCodexUsageStale })
        }
    }
}

@MainActor
private final class UsageResetTestClock {
    private(set) var now: Date
    private var sleepers: [UUID: (deadline: Date, wake: AsyncStream<Void>.Continuation)] = [:]
    var nextWake: Date? { sleepers.values.map(\.deadline).min() }

    init(now: Date) {
        self.now = now
    }

    func sleep(until deadline: Date) async throws {
        try Task.checkCancellation()
        guard deadline > now else { return }
        let (stream, wake) = AsyncStream<Void>.makeStream()
        let id = UUID()
        sleepers[id] = (deadline, wake)
        defer { sleepers[id] = nil }
        for await _ in stream {}
        try Task.checkCancellation()
        guard now >= deadline else { throw CancellationError() }
    }

    func advance(to date: Date) {
        now = date
        for sleeper in sleepers.values where sleeper.deadline <= date {
            sleeper.wake.finish()
        }
    }

    func stop() {
        for sleeper in sleepers.values {
            sleeper.wake.finish()
        }
    }
}

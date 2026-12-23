import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AgentRuntimeIdleCleanupTests {
    // SESSION-F-001：リモート用AgentRuntimeで、処理中でないセッションの購読者が0になってから30秒経過すると自動で終了・削除され、ローカル用では自動終了しない。
    @Test(.timeLimit(.minutes(1)))
    func closesIdleSessionOnRemoteRuntimeAndKeepsLocalRuntime() async throws {
        // SESSION-F-001 基準：リモート用の既定アイドル回収時間は30秒である。
        #expect(AgentRuntime.remoteIdleSessionLifetime == .seconds(30))

        let remote = try await makeSession(idle: .milliseconds(80))
        defer { remote.runtime.shutdown() }
        let remoteSnapshot = try remote.runtime.openSnapshot(sessionID: remote.id)
        try remote.runtime.releaseSnapshot(sessionID: remote.id, snapshotID: remoteSnapshot.id)

        // SESSION-F-001 基準：購読者0の直後は即時終了しない。
        try expectAlive(remote.id, in: remote.runtime, adapter: remote.adapter)

        // SESSION-F-001 基準：待機時間経過後に自動で終了・削除され、アダプタもcloseされる。
        await expectClosed(remote.id, in: remote.runtime, adapter: remote.adapter)
        #expect(remote.runtime.list().isEmpty)

        let local = try await makeSession(idle: nil)
        defer { local.runtime.shutdown() }
        let localSnapshot = try local.runtime.openSnapshot(sessionID: local.id)
        try local.runtime.releaseSnapshot(sessionID: local.id, snapshotID: localSnapshot.id)
        try await Task.sleep(for: .milliseconds(180))

        // SESSION-F-001 基準：ローカル用（idleSessionLifetime未設定）では購読者0のままでも自動終了しない。
        try expectAlive(local.id, in: local.runtime, adapter: local.adapter)
    }

    // SESSION-F-002：購読者0から30秒経過前に新しいsnapshotが開かれた場合、自動終了はキャンセルされセッションは維持される。
    @Test(.timeLimit(.minutes(1)))
    func cancelsIdleCleanupWhenNewSnapshotOpensBeforeExpiry() async throws {
        let session = try await makeSession(idle: .milliseconds(180))
        defer { session.runtime.shutdown() }

        let first = try session.runtime.openSnapshot(sessionID: session.id)
        try session.runtime.releaseSnapshot(sessionID: session.id, snapshotID: first.id)

        try await Task.sleep(for: .milliseconds(40))
        let second = try session.runtime.openSnapshot(sessionID: session.id)
        try await Task.sleep(for: .milliseconds(240))

        // SESSION-F-002 基準：期限前に新しいsnapshotを開くと自動終了がキャンセルされ、元の期限後もセッションは維持される。
        try expectAlive(session.id, in: session.runtime, adapter: session.adapter)

        // SESSION-F-002 基準：再購読したsnapshotを解放した後は、再度待機時間経過で自動終了される。
        try session.runtime.releaseSnapshot(sessionID: session.id, snapshotID: second.id)
        await expectClosed(session.id, in: session.runtime, adapter: session.adapter)
    }

    // SESSION-F-003：処理中（isRunning・isResuming・isChangingModel）のセッションは購読者0で30秒過ぎても中断・削除されず、完了後も購読者0なら30秒経過後に自動で終了・削除される。
    @Test(.timeLimit(.minutes(1)), arguments: IdleCleanupBusyPhase.allCases)
    func defersIdleCleanupWhileProcessingAndClosesAfterCompletion(phase: IdleCleanupBusyPhase) async throws {
        let session = try await makeSession(idle: .milliseconds(80))
        defer { session.runtime.shutdown() }

        let snapshot = try session.runtime.openSnapshot(sessionID: session.id)
        try await startProcessing(phase, sessionID: session.id, in: session.runtime, adapter: session.adapter)
        try session.runtime.releaseSnapshot(sessionID: session.id, snapshotID: snapshot.id)
        try await Task.sleep(for: .milliseconds(180))

        // SESSION-F-003 基準：処理中は購読者0で待機時間を過ぎても中断・削除されない。
        #expect(phase.isActive(in: try session.runtime.state(sessionID: session.id)))
        try expectAlive(session.id, in: session.runtime, adapter: session.adapter)

        try await finishProcessing(phase, sessionID: session.id, in: session.runtime, adapter: session.adapter)

        // SESSION-F-003 基準：処理完了後も購読者0なら待機時間経過後に自動で終了・削除される。
        await expectClosed(session.id, in: session.runtime, adapter: session.adapter)
    }

    // SESSION-F-004：一度もsnapshotが開かれず放置されたセッションと、snapshotのアイドル失効（5分）で購読者0になったセッションも、処理中でなければ30秒経過後に自動で終了・削除される。
    @Test(.timeLimit(.minutes(1)))
    func closesNeverSubscribedAndSnapshotExpiredSessions() async throws {
        // SESSION-F-004 基準：snapshotの既定アイドル失効時間は5分（300秒）である。
        #expect(AgentSynchronization.defaultIdleLifetime == .seconds(300))

        let unsubscribed = try await makeSession(idle: .milliseconds(80))
        defer { unsubscribed.runtime.shutdown() }

        // SESSION-F-004 基準：一度もsnapshotが開かれず放置されたセッションは待機時間経過後に自動で終了・削除される。
        await expectClosed(unsubscribed.id, in: unsubscribed.runtime, adapter: unsubscribed.adapter)

        let expired = try await makeSession(idle: .milliseconds(200), snapshot: .milliseconds(80))
        defer { expired.runtime.shutdown() }
        let snapshot = try expired.runtime.openSnapshot(sessionID: expired.id)

        try await Task.sleep(for: .milliseconds(120))

        // SESSION-F-004 基準：snapshotのアイドル失効時点ではセッション本体は残存し、失効後の待機時間経過で自動で終了・削除される。
        #expect {
            _ = try expired.runtime.snapshotPage(sessionID: expired.id, snapshotID: snapshot.id)
        } throws: { ($0 as? AgentError)?.code == .resyncRequired }
        try expectAlive(expired.id, in: expired.runtime, adapter: expired.adapter)
        await expectClosed(expired.id, in: expired.runtime, adapter: expired.adapter)
    }

    private func makeSession(
        idle: Duration?,
        snapshot: Duration = AgentSynchronization.defaultIdleLifetime
    ) async throws -> (adapter: IdleCleanupStubAdapter, runtime: AgentRuntime, id: UUID) {
        let adapter = IdleCleanupStubAdapter()
        let runtime = AgentRuntime(idleSessionLifetime: idle, snapshotIdleLifetime: snapshot) { _ in adapter }
        let state = try await runtime.create(kind: .codex, directory: "/workspace")
        return (adapter, runtime, state.id)
    }

    private func expectAlive(
        _ id: UUID,
        in runtime: AgentRuntime,
        adapter: IdleCleanupStubAdapter,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(try runtime.state(sessionID: id).isClosed == false, sourceLocation: sourceLocation)
        #expect(adapter.closeCount == 0, sourceLocation: sourceLocation)
    }

    private func expectClosed(
        _ id: UUID,
        in runtime: AgentRuntime,
        adapter: IdleCleanupStubAdapter,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let removed = await waitUntil { isSessionMissing(id, in: runtime) }
        #expect(removed, sourceLocation: sourceLocation)
        #expect(adapter.closeCount == 1, sourceLocation: sourceLocation)
    }

    private func startProcessing(
        _ phase: IdleCleanupBusyPhase,
        sessionID: UUID,
        in runtime: AgentRuntime,
        adapter: IdleCleanupStubAdapter
    ) async throws {
        switch phase {
        case .runningWithApproval:
            _ = try runtime.execute(sessionID: sessionID, command: .init(action: .send([.text("実行して")])))
            let approval = AgentApprovalRequest(
                reason: "Run command", command: "git status", directory: "/workspace",
                changePreview: nil, permissionsDescription: nil, details: nil
            )
            adapter.emit(.output(.request(AgentRequest(id: "req-approval", kind: .approval(approval)))))
            #expect(await waitUntil { (try? runtime.state(sessionID: sessionID).exchanges.last?.pendingRequests.count) == 1 })
        case .resuming:
            adapter.holdsOperation = true
            let entry = AgentHistoryEntry(id: "thread-1", name: "History", preview: "Preview",
                                          directory: "/workspace", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
            _ = try runtime.execute(sessionID: sessionID, command: .init(action: .resume(entry)))
            #expect(await waitUntil { adapter.isBlocked })
        case .changingModel:
            adapter.holdsOperation = true
            let option = AgentModelOption(id: "model-high", modelID: "model", displayName: "Model",
                                          description: "", effort: "high", isDefaultEffort: true)
            _ = try runtime.execute(sessionID: sessionID, command: .init(action: .changeModel(option)))
            #expect(await waitUntil { adapter.isBlocked })
        }
    }

    private func finishProcessing(
        _ phase: IdleCleanupBusyPhase,
        sessionID: UUID,
        in runtime: AgentRuntime,
        adapter: IdleCleanupStubAdapter
    ) async throws {
        switch phase {
        case .runningWithApproval: adapter.emit(.completed)
        case .resuming, .changingModel: adapter.releaseOperation()
        }
        #expect(await waitUntil {
            guard let current = try? runtime.state(sessionID: sessionID) else { return false }
            return !phase.isActive(in: current)
        })
    }

    private func isSessionMissing(_ sessionID: UUID, in runtime: AgentRuntime) -> Bool {
        do {
            _ = try runtime.state(sessionID: sessionID)
            return false
        } catch let error as AgentError {
            return error.code == .notFound
        } catch {
            return false
        }
    }
}

enum IdleCleanupBusyPhase: CaseIterable, Sendable {
    case runningWithApproval, resuming, changingModel

    func isActive(in state: AgentSessionState) -> Bool {
        switch self {
        case .runningWithApproval: state.isRunning && state.exchanges.last?.pendingRequests.count == 1
        case .resuming: state.isResuming
        case .changingModel: state.isChangingModel
        }
    }
}

@MainActor
private final class IdleCleanupStubAdapter: AgentAdapter {
    let kind = AgentKind.codex
    let events: AsyncStream<AgentEvent>
    private let emitter: AsyncStream<AgentEvent>.Continuation
    private var gate: CheckedContinuation<Void, any Error>?
    private(set) var closeCount = 0
    var holdsOperation = false
    var isBlocked: Bool { gate != nil }

    init() {
        let stream = AsyncStream<AgentEvent>.makeStream()
        events = stream.stream
        emitter = stream.continuation
    }

    func emit(_ event: AgentEvent) { emitter.yield(event) }
    func connect(directory: String) async throws {}
    func send(_ input: [AgentInput]) async throws {}
    func sendAdditionalInput(_ input: [AgentInput]) async throws {}
    func interrupt() async throws {}
    func loadModelOptions() async throws -> [AgentModelOption] { [] }
    func loadSkills() async throws -> [AgentSkill] { [] }
    func loadStatus() async throws -> [AgentContent] { [] }
    func respond(to requestID: String, with response: AgentResponse) async throws {}
    func loadHistory(cursor: String?) async throws -> AgentHistoryPage { .init(entries: [], nextCursor: nil) }
    func changeModel(_ option: AgentModelOption) async throws { try await waitIfHeld() }

    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot {
        try await waitIfHeld()
        return AgentHistorySnapshot(entry: entry, exchanges: [], selectedModelOption: nil)
    }

    func releaseOperation() {
        gate?.resume()
        gate = nil
    }

    func close() {
        closeCount += 1
        gate?.resume(throwing: CancellationError())
        gate = nil
        emitter.finish()
    }

    private func waitIfHeld() async throws {
        guard holdsOperation else { return }
        try await withCheckedThrowingContinuation { gate = $0 }
    }
}

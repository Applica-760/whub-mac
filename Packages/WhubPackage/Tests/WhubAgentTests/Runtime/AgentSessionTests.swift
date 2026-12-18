import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AgentSessionTests {
    // CP-F-025・CP-F-026 経路：AgentSession が承認選択肢IDの応答を検証してアダプタへ転送する。
    @Test(.timeLimit(.minutes(1)))
    func forwardsValidApprovalOptionAndRejectsUnknownOption() async throws {
        let adapter = StubAdapter()
        let session = AgentSession(directory: "/workspace", adapter: adapter)
        defer { session.close() }
        let approval = AgentApprovalRequest(
            reason: "Run command", command: "git status", directory: nil,
            changePreview: nil, permissionsDescription: nil, details: nil,
            options: [
                .init(id: "allow-once", label: "Allow once", isAllow: true),
                .init(id: "reject-always", label: "Reject always", isAllow: false),
            ]
        )
        let request = AgentRequest(id: "req-approval", kind: .approval(approval))
        try await startTurn(in: session, adapter: adapter, emitting: request)

        // 基準：一覧外の optionID は .invalidInput で拒否し、アダプタへ送らない。
        #expect {
            _ = try session.execute(AgentCommand(action: .respond(requestID: request.id, response: .approvalOption(id: "unknown"))))
        } throws: { ($0 as? AgentError)?.code == .invalidInput }
        #expect(adapter.responses.isEmpty)

        // 基準：提示された optionID はそのままアダプタへ転送される。
        let command = AgentCommand(action: .respond(requestID: request.id, response: .approvalOption(id: "allow-once")))
        _ = try session.execute(command)
        let state = try await waitForCommand(command.id, in: session)
        #expect(state.commands.first(where: { $0.id == command.id })?.status == .completed)
        #expect(adapter.responses.count == 1)
        #expect(adapter.responses.first?.requestID == request.id)
        #expect(adapter.responses.first?.response == .approvalOption(id: "allow-once"))
    }

    // CP-F-028 経路：AgentSession が辞退・キャンセル可能な質問の応答だけをアダプタへ転送する。
    @Test(.timeLimit(.minutes(1)), arguments: [AgentResponse.declineQuestions, .cancelQuestions])
    func forwardsQuestionDismissOnlyWhenAllowed(response: AgentResponse) async throws {
        let question = AgentQuestion(id: "q1", prompt: "選択してください", options: [], isSecret: false)

        let fixedAdapter = StubAdapter()
        let fixedSession = AgentSession(directory: "/workspace", adapter: fixedAdapter)
        defer { fixedSession.close() }
        let nonDismissable = AgentRequest(id: "req-fixed", kind: .questions([question]), allowsDismiss: false)
        try await startTurn(in: fixedSession, adapter: fixedAdapter, emitting: nonDismissable)

        // 基準：allowsDismiss が false の質問では辞退・キャンセルを .invalidInput で拒否する。
        #expect {
            _ = try fixedSession.execute(AgentCommand(action: .respond(requestID: nonDismissable.id, response: response)))
        } throws: { ($0 as? AgentError)?.code == .invalidInput }
        #expect(fixedAdapter.responses.isEmpty)

        let dismissAdapter = StubAdapter()
        let dismissSession = AgentSession(directory: "/workspace", adapter: dismissAdapter)
        defer { dismissSession.close() }
        let dismissable = AgentRequest(id: "req-dismiss", kind: .questions([question]), allowsDismiss: true)
        try await startTurn(in: dismissSession, adapter: dismissAdapter, emitting: dismissable)

        // 基準：allowsDismiss が true の質問では辞退・キャンセルをそのままアダプタへ転送する。
        let command = AgentCommand(action: .respond(requestID: dismissable.id, response: response))
        _ = try dismissSession.execute(command)
        let state = try await waitForCommand(command.id, in: dismissSession)
        #expect(state.commands.first(where: { $0.id == command.id })?.status == .completed)
        #expect(dismissAdapter.responses.count == 1)
        #expect(dismissAdapter.responses.first?.requestID == dismissable.id)
        #expect(dismissAdapter.responses.first?.response == response)
    }

    private func startTurn(in session: AgentSession, adapter: StubAdapter, emitting request: AgentRequest) async throws {
        _ = try session.execute(AgentCommand(action: .send([.text("実行して")])))
        adapter.emit(.output(.request(request)))
        var state = session.state
        while state.exchanges.last?.pendingRequests.contains(where: { $0.id == request.id }) != true {
            state = try await session.changes(after: state.revision)
        }
    }

    private func waitForCommand(_ id: UUID, in session: AgentSession) async throws -> AgentSessionState {
        var state = session.state
        while state.commands.first(where: { $0.id == id })?.status == .accepted {
            state = try await session.changes(after: state.revision)
        }
        return state
    }

    @MainActor
    private final class StubAdapter: AgentAdapter {
        let kind = AgentKind.copilot
        let events: AsyncStream<AgentEvent>
        private let emitter: AsyncStream<AgentEvent>.Continuation
        private(set) var responses: [(requestID: String, response: AgentResponse)] = []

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
        func changeModel(_ option: AgentModelOption) async throws {}
        func respond(to requestID: String, with response: AgentResponse) async throws {
            responses.append((requestID, response))
        }
        func loadHistory(cursor: String?) async throws -> AgentHistoryPage { .init(entries: [], nextCursor: nil) }
        func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot {
            throw AgentError(.unsupported, "unused")
        }
        func close() { emitter.finish() }
    }
}

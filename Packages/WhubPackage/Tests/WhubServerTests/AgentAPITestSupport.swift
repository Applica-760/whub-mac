import Foundation
import Hummingbird
import Testing
@testable import WhubClient
@testable import WhubAgent
@testable import WhubServer

@MainActor
final class AgentAPITestAdapter: AgentAdapter {
    let kind = AgentKind.codex
    let events: AsyncStream<AgentEvent>
    private let emitter: AsyncStream<AgentEvent>.Continuation
    var sent: [[AgentInput]] = []
    var closes = 0
    var cursor: String?
    private var requests: [String: AgentRequest] = [:]
    let option = AgentModelOption(id: "model-high", modelID: "model", displayName: "Model", description: "",
                                  effort: "high", isDefaultEffort: true)
    let skill = AgentSkill(id: "/skills/example", name: "example", description: "Example")
    let entry = AgentHistoryEntry(id: "history-thread", name: "History", preview: "Preview", directory: "/workspace",
                                  updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

    init() {
        let stream = AsyncStream<AgentEvent>.makeStream()
        events = stream.stream
        emitter = stream.continuation
    }

    func emit(_ event: AgentEvent) {
        if case .output(.request(let request)) = event { requests[request.id] = request }
        emitter.yield(event)
    }
    func connect(directory: String) async throws {}
    func send(_ input: [AgentInput]) async throws {
        sent.append(input)
        emit(.conversationIDChanged("live-thread"))
    }
    func sendAdditionalInput(_ input: [AgentInput]) async throws {}
    func interrupt() async throws { emit(.interrupted) }
    func loadModelOptions() async throws -> [AgentModelOption] { [option] }
    func loadSkills() async throws -> [AgentSkill] { [skill] }
    func loadStatus() async throws -> [AgentContent] { [.code("Status")] }
    func changeModel(_ option: AgentModelOption) async throws { emit(.modelOptionChanged(option)) }
    func respond(to requestID: String, with response: AgentResponse) async throws {
        guard var request = requests[requestID] else { throw AgentError(.notFound, "Unknown request") }
        switch response {
        case .approval(let allow): request.outcome = allow ? .accepted : .declined
        case .approvalOption: request.outcome = .accepted
        case .answers: request.outcome = .answered
        case .declineQuestions: request.outcome = .declined
        case .cancelQuestions: request.outcome = .cancelled
        }
        emit(.output(.request(request)))
    }
    func loadHistory(cursor: String?) async throws -> AgentHistoryPage {
        self.cursor = cursor
        return AgentHistoryPage(entries: [entry], nextCursor: "next + 日本語/%")
    }
    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot {
        var exchange = AgentExchange(input: [.text("Restored")])
        exchange.status = .completed
        return AgentHistorySnapshot(entry: entry, exchanges: [exchange], selectedModelOption: option)
    }
    func close() { closes += 1; emitter.finish() }
}

@MainActor
final class AgentAPITestFactory {
    var adapters: [AgentAPITestAdapter] = []

    func make(_ kind: AgentKind) throws -> any AgentAdapter {
        guard kind == .codex else { throw AgentError(.unsupported, "Not implemented") }
        let adapter = AgentAPITestAdapter()
        adapters.append(adapter)
        return adapter
    }
}

func agentTestRouter(
    _ runtime: AgentRuntime,
    waitForPollTimeout: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }
) -> Router<BasicRequestContext> {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let configuration = ManagerConfiguration(environment: .dev, source: directory, swift: "/usr/bin/swift",
                                             service: "fixture", healthURL: URL(string: "http://127.0.0.1/ping")!)
    let manager = ManagerAPI(manager: ServerManager(root: directory.appendingPathComponent(".build/agent-api-tests")),
                             configuration: configuration, executable: directory, running: nil)
    return makeRouter(files: FilesAPI(), manager: manager,
                      agent: .init(runtime: runtime, waitForPollTimeout: waitForPollTimeout))
}

@MainActor
func agentState(_ runtime: AgentRuntime, id: UUID,
                matching predicate: @Sendable (AgentSessionState) -> Bool) async throws -> AgentSessionState {
    for _ in 0..<200 {
        let state = try runtime.state(sessionID: id)
        if predicate(state) { return state }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw AgentError(.adapterFailed, "Timed out waiting for state")
}

func expectAgentState(_ actual: AgentSessionState, _ expected: AgentSessionState) throws {
    // JSON timestamps round-trip through floating-point milliseconds, unlike an in-process Date().
    let difference = abs(actual.createdAt.timeIntervalSince(expected.createdAt))
    #expect(difference < 0.000_001)
    func fields(_ state: AgentSessionState) throws -> [String: AgentJSONValue] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let value = try JSONDecoder().decode(AgentJSONValue.self, from: encoder.encode(state))
        guard case .object(var values) = value else { throw WhubClientError.invalidResponse }
        values.removeValue(forKey: "createdAt")
        return values
    }
    let matches = try fields(actual) == fields(expected)
    #expect(matches)
}

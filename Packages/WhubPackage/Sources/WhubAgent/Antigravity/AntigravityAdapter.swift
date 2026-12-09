import Foundation

@MainActor
final class AntigravityAdapter: AgentAdapter {
    let kind = AgentKind.antigravity
    let events: AsyncStream<AgentEvent>

    private enum Connection {
        case idle, connecting, ready(sessionID: String), closed
    }

    private struct Turn {
        let answerID = UUID().uuidString
        var markdown = ""
        var toolUses: [String: AgentToolUse] = [:]
        var hasSentPrompt = false
        var stopRequested = false

        func output(status: AgentExecutionStatus) -> AgentEvent {
            .output(.message(AgentMessage(id: answerID, role: .answer, title: "回答",
                                          content: .markdown(markdown), status: status)))
        }
    }

    private struct PendingRequest {
        let rpcID: Any
        let method: String
        let params: [String: Any]
        var request: AgentRequest
    }

    private let client: AntigravityClient
    private let emitter: AsyncStream<AgentEvent>.Continuation
    private var connection = Connection.idle
    private var turn: Turn?
    private var promptTask: Task<Void, Never>?
    private var pendingRequests: [String: PendingRequest] = [:]

    convenience init(executable: String? = nil, request: AntigravityClient.Request? = nil) {
        self.init(client: AntigravityClient(executable: executable, request: request))
    }

    init(client: AntigravityClient) {
        self.client = client
        let stream = AsyncStream<AgentEvent>.makeStream()
        events = stream.stream
        emitter = stream.continuation
        client.onEvent = { [weak self] method, params, requestID in
            self?.receive(method, params: params, requestID: requestID)
        }
        client.onDisconnect = { [weak self] message in
            self?.finish(.failed(message), status: .failed)
            self?.close()
        }
    }

    func connect(directory: String) async throws {
        guard case .idle = connection else {
            throw AgentError(.conflict, "現在の状態ではAntigravityに接続できません。")
        }
        connection = .connecting
        let cwd = URL(fileURLWithPath: directory).standardizedFileURL
        do {
            try await client.connect(directory: cwd)
            let result = try await client.request("session/new", ["cwd": cwd.path, "mcpServers": []])
            try Task.checkCancellation()
            guard case .connecting = connection else { throw CancellationError() }
            guard let sessionID = result["sessionId"] as? String, !sessionID.isEmpty else {
                throw AgentError(.adapterFailed, "AntigravityのセッションIDを取得できませんでした。")
            }
            connection = .ready(sessionID: sessionID)
            emitter.yield(.conversationIDChanged(sessionID))
        } catch {
            close()
            throw error
        }
    }

    func send(_ input: [AgentInput]) async throws {
        guard case .ready(let sessionID) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard turn == nil else { throw AgentError(.conflict, "Antigravityの会話は実行中です。") }
        let prompt = try AntigravityMapping.prompt(input)
        turn = Turn()
        promptTask = Task { [weak self] in
            await self?.runPrompt(prompt, sessionID: sessionID)
        }
    }

    func interrupt() async throws {
        guard case .ready(let sessionID) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard var active = turn else { return }
        active.stopRequested = true
        turn = active
        guard active.hasSentPrompt else { return }
        do {
            try client.notify("session/cancel", ["sessionId": sessionID])
        } catch {
            if turn?.answerID == active.answerID { turn?.stopRequested = false }
            throw error
        }
    }

    func respond(to requestID: String, with response: AgentResponse) async throws {
        guard case .ready = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard let pending = pendingRequests[requestID] else {
            throw AgentError(.notFound, "未回答の要求を確認できませんでした。")
        }
        let mapped = try AntigravityMapping.response(response, to: pending.request, params: pending.params)
        try client.respond(id: pending.rpcID, result: mapped.result)
        resolve(requestID, outcome: mapped.outcome)
    }

    private func runPrompt(_ prompt: [[String: String]], sessionID: String) async {
        guard var active = turn else { return }
        if active.stopRequested {
            finish(.interrupted, status: .interrupted)
            return
        }
        active.hasSentPrompt = true
        turn = active
        do {
            try Task.checkCancellation()
            let result = try await client.request("session/prompt", ["sessionId": sessionID, "prompt": prompt], timeout: nil)
            switch result["stopReason"] as? String {
            case "end_turn": finish(.completed, status: .completed)
            case "cancelled": finish(.interrupted, status: .interrupted)
            case let reason?: finish(.failed("Antigravityが回答を終了しました（\(reason)）。"), status: .failed)
            case nil: finish(.failed("Antigravityの終了理由を確認できませんでした。"), status: .failed)
            }
        } catch {
            finish(.failed(error.localizedDescription), status: .failed)
        }
    }

    private func receive(_ method: String, params: [String: Any], requestID: Any? = nil) {
        guard case .ready(let sessionID) = connection else { return }
        if let requestID {
            do {
                guard turn != nil, params["sessionId"] == nil || params["sessionId"] as? String == sessionID else {
                    throw AgentError(.adapterFailed, "要求の対象となる実行を確認できませんでした。")
                }
                let request = try AntigravityMapping.request(method: method, params: params, rpcID: requestID)
                guard pendingRequests[request.id] == nil else { return }
                pendingRequests[request.id] = PendingRequest(rpcID: requestID, method: method, params: params, request: request)
                emitter.yield(.output(.request(request)))
            } catch {
                do { try client.rejectUnsupported(id: requestID, method: method) }
                catch { finish(.failed(error.localizedDescription), status: .failed) }
            }
            return
        }
        guard method == "session/update",
              params["sessionId"] as? String == sessionID,
              let update = params["update"] as? [String: Any],
              var active = turn else { return }

        let event: AgentEvent
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                  let text = content["text"] as? String, !text.isEmpty else { return }
            active.markdown += text
            event = active.output(status: .running)
        case "tool_call", "tool_call_update":
            guard let id = update["toolCallId"] as? String,
                  let toolUse = AntigravityMapping.toolUse(id: id, update: update, previous: active.toolUses[id]) else { return }
            active.toolUses[id] = toolUse
            event = .output(.toolUse(toolUse))
        default:
            return
        }
        turn = active
        emitter.yield(event)
    }

    private func resolve(_ id: String, outcome: AgentRequestOutcome) {
        guard var pending = pendingRequests.removeValue(forKey: id) else { return }
        pending.request.outcome = outcome
        emitter.yield(.output(.request(pending.request)))
    }

    private func finish(_ event: AgentEvent, status: AgentExecutionStatus) {
        guard let active = turn else { return }
        for id in Array(pendingRequests.keys) { resolve(id, outcome: .unanswered) }
        turn = nil
        promptTask = nil
        if !active.markdown.isEmpty { emitter.yield(active.output(status: status)) }
        emitter.yield(event)
    }

    func close() {
        connection = .closed
        pendingRequests.removeAll()
        turn = nil
        promptTask?.cancel()
        promptTask = nil
        client.close()
        emitter.finish()
    }

    func sendAdditionalInput(_ input: [AgentInput]) async throws { throw unsupported("追加送信") }
    func loadModelOptions() async throws -> [AgentModelOption] { throw unsupported("モデル一覧の取得") }
    func loadSkills() async throws -> [AgentSkill] { throw unsupported("スキル一覧の取得") }
    func loadStatus() async throws -> [AgentContent] { throw unsupported("状態の取得") }
    func changeModel(_ option: AgentModelOption) async throws { throw unsupported("モデル変更") }
    func loadHistory(cursor: String?) async throws -> AgentHistoryPage { throw unsupported("履歴一覧の取得") }
    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot { throw unsupported("履歴の再開") }

    private func unsupported(_ operation: String) -> AgentError {
        AgentError(.unsupported, "Antigravityの\(operation)には対応していません。")
    }
}

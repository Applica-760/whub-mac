import Foundation

@MainActor
final class CopilotAdapter: AgentAdapter {
    typealias Incoming = CopilotClient.Incoming

    private enum Connection {
        case idle, connecting, connected(directory: URL), closed
    }

    private struct Turn {
        var plainAnswer: String? = ""
        var tools: [String: AgentToolUse] = [:]
        var stopRequested = false
    }

    private struct PendingRequest {
        let rpcID: Any
        let reply: CopilotMapping.ReplyContext
        var request: AgentRequest
    }

    let kind = AgentKind.copilot
    let events: AsyncStream<AgentEvent>
    private let emitter: AsyncStream<AgentEvent>.Continuation
    private let client: CopilotClient
    private var connection = Connection.idle
    private var sessionID: String?
    private var turn: Turn?
    private var promptTask: Task<Void, Never>?
    private var pendingRequests: [String: PendingRequest] = [:]

    convenience init(executable: String? = nil) {
        self.init(client: CopilotClient(executable: executable))
    }

    convenience init(start: @escaping CopilotClient.Start, write: @escaping CopilotClient.Write) {
        self.init(client: CopilotClient(start: start, write: write))
    }

    private init(client: CopilotClient) {
        self.client = client
        let stream = AsyncStream<AgentEvent>.makeStream()
        events = stream.stream
        emitter = stream.continuation
        client.onNotification = { [weak self] method, params in self?.receive(method, params: params) }
        client.onRequest = { [weak self] method, params, id in self?.receiveRequest(method, params: params, id: id) ?? false }
        client.onDisconnect = { [weak self] reason in
            self?.finish(.failed(reason))
            self?.close()
        }
    }

    func connect(directory: String) async throws {
        guard case .idle = connection else {
            throw AgentError(.conflict, "現在の状態ではCopilotに接続できません。")
        }
        let cwd = URL(fileURLWithPath: directory).standardizedFileURL
        connection = .connecting
        do {
            try await client.start(directory: cwd)
            try Task.checkCancellation()
            guard case .connecting = connection else { throw CancellationError() }
            let initialized = try await client.request("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": [
                    "elicitation": ["form": [:]],
                    "_meta": ["github.com/copilot": [
                        "interactive": true, "events": ["assistant.message"],
                    ]],
                ],
            ])
            try Task.checkCancellation()
            guard case .connecting = connection else { throw CancellationError() }
            guard initialized["protocolVersion"] as? Int == 1 else {
                throw AgentError(.unsupported, "CopilotとACP v1で接続できませんでした。")
            }
            connection = .connected(directory: cwd)
        } catch {
            close()
            throw error
        }
    }

    func send(_ input: [AgentInput]) async throws {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        guard turn == nil else { throw AgentError(.conflict, "Copilotの会話は実行中です。") }
        let texts = try input.map { part in
            guard case .text(let text) = part else {
                throw AgentError(.unsupported, "Copilotには現在テキストだけを送信できます。")
            }
            return text
        }
        let text = texts.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError(.invalidInput, "入力が空です。")
        }
        turn = Turn()
        promptTask = Task { [weak self] in
            await self?.runPrompt(text, directory: directory)
        }
    }

    func close() {
        connection = .closed
        promptTask?.cancel()
        promptTask = nil
        sessionID = nil
        turn = nil
        pendingRequests.removeAll()
        client.close()
        emitter.finish()
    }

    func interrupt() async throws {
        turn?.stopRequested = true
        guard let sessionID else { return }
        try client.notify("session/cancel", ["sessionId": sessionID])
    }

    func respond(to requestID: String, with response: AgentResponse) async throws {
        guard var pending = pendingRequests[requestID] else {
            throw AgentError(.notFound, "未回答の要求を確認できませんでした。")
        }
        let mapped = try CopilotMapping.response(response, for: pending.request, reply: pending.reply)
        try client.respond(id: pending.rpcID, result: mapped.result)
        pendingRequests.removeValue(forKey: requestID)
        pending.request.outcome = mapped.outcome
        emitter.yield(.output(.request(pending.request)))
    }

    func sendAdditionalInput(_ input: [AgentInput]) async throws { throw unsupported("追送") }
    func loadModelOptions() async throws -> [AgentModelOption] { throw unsupported("モデルの取得") }
    func loadSkills() async throws -> [AgentSkill] { throw unsupported("スキルの取得") }
    func loadStatus() async throws -> [AgentContent] { throw unsupported("利用状況の取得") }
    func changeModel(_ option: AgentModelOption) async throws { throw unsupported("モデルの変更") }
    func loadHistory(cursor: String?) async throws -> AgentHistoryPage { throw unsupported("履歴の取得") }
    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot { throw unsupported("会話の再開") }

    private func unsupported(_ operation: String) -> AgentError {
        AgentError(.unsupported, "Copilotは現在、\(operation)に対応していません。")
    }

    private func prepareSession(directory: URL) async throws -> String {
        if let sessionID { return sessionID }
        let created: [String: Any]
        do {
            created = try await client.request("session/new", ["cwd": directory.path, "mcpServers": []])
        } catch let error as CopilotClient.RPCError where error.code == -32000 {
            throw AgentError(.adapterFailed, "Copilot CLIにサインインが必要です。ターミナルで copilot login を実行してください。")
        }
        try Task.checkCancellation()
        guard let id = created["sessionId"] as? String, !id.isEmpty else {
            throw AgentError(.adapterFailed, "CopilotのセッションIDを取得できませんでした。")
        }
        sessionID = id
        emitter.yield(.conversationIDChanged(id))
        return id
    }

    private func runPrompt(_ text: String, directory: URL) async {
        do {
            let id = try await prepareSession(directory: directory)
            if turn?.stopRequested == true {
                finish(.interrupted)
                return
            }
            let result = try await client.request("session/prompt", [
                "sessionId": id, "prompt": [["type": "text", "text": text]],
            ], timeout: nil)
            switch result["stopReason"] as? String {
            case "end_turn": finish(.completed)
            case "cancelled": finish(.interrupted)
            case let reason?: finish(.failed("Copilotが回答を終了しました（\(reason)）。"))
            case nil: finish(.failed("Copilotの終了理由を確認できませんでした。"))
            }
        } catch {
            finish(.failed(error.localizedDescription))
        }
    }

    private func receive(_ method: String, params: [String: Any]) {
        guard turn != nil, let sessionID, params["sessionId"] as? String == sessionID else { return }
        switch method {
        case "session/update":
            guard let update = params["update"] as? [String: Any] else { return }
            receiveUpdate(update)
        case "github.com/copilot/sessionEvent":
            guard params["agentId"] == nil, params["type"] as? String == "assistant.message",
                  let data = params["data"] as? [String: Any], let message = CopilotMapping.message(data) else { return }
            turn?.plainAnswer = nil
            emitter.yield(.output(.message(message)))
        default:
            break
        }
    }

    private func receiveUpdate(_ update: [String: Any]) {
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            // CopilotのID付き断片は、進捗か回答かを区別できるassistant.messageを待つ。
            guard update["messageId"] == nil, let content = update["content"] as? [String: Any],
                  content["type"] as? String == "text", let text = content["text"] as? String else { return }
            turn?.plainAnswer?.append(text)
        case "tool_call", "tool_call_update":
            turn?.plainAnswer = nil
            guard let id = update["toolCallId"] as? String,
                  let tool = CopilotMapping.toolUse(id: id, update: update, previous: turn?.tools[id]) else { return }
            turn?.tools[id] = tool
            emitter.yield(.output(.toolUse(tool)))
        default:
            break
        }
    }

    private func receiveRequest(_ method: String, params: [String: Any], id: Any) -> Bool {
        guard turn != nil, let sessionID, params["sessionId"] as? String == sessionID,
              let mapped = CopilotMapping.request(method: method, params: params, rpcID: id) else { return false }
        pendingRequests[mapped.request.id] = PendingRequest(rpcID: id, reply: mapped.reply, request: mapped.request)
        emitter.yield(.output(.request(mapped.request)))
        return true
    }

    private func finish(_ event: AgentEvent) {
        guard let turn else { return }
        self.turn = nil
        promptTask = nil
        for key in Array(pendingRequests.keys) {
            guard var pending = pendingRequests.removeValue(forKey: key) else { continue }
            pending.request.outcome = .unanswered
            emitter.yield(.output(.request(pending.request)))
        }
        if case .completed = event, let answer = turn.plainAnswer, !answer.isEmpty {
            emitter.yield(.output(.message(AgentMessage(id: UUID().uuidString, role: .answer, title: "回答",
                                                        content: .markdown(answer), status: .completed))))
        }
        emitter.yield(event)
    }
}

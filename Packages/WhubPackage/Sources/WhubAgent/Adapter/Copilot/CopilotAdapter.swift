import Foundation

@MainActor
final class CopilotAdapter: AgentAdapter {
    typealias Incoming = CopilotClient.Incoming

    private enum Connection {
        case idle, connecting, connected(directory: URL), closed
    }

    let kind = AgentKind.copilot
    let events: AsyncStream<AgentEvent>
    private let emitter: AsyncStream<AgentEvent>.Continuation
    private let client: CopilotClient
    private var connection = Connection.idle
    private var sessionID: String?
    private var answer: String?
    private var promptTask: Task<Void, Never>?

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
                "clientCapabilities": ["_meta": ["github.com/copilot": ["interactive": true]]],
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
        guard answer == nil else { throw AgentError(.conflict, "Copilotの会話は実行中です。") }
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
        answer = ""
        promptTask = Task { [weak self] in
            await self?.runPrompt(text, directory: directory)
        }
    }

    func close() {
        connection = .closed
        promptTask?.cancel()
        promptTask = nil
        sessionID = nil
        answer = nil
        client.close()
        emitter.finish()
    }

    func sendAdditionalInput(_ input: [AgentInput]) async throws { throw unsupported("追送") }
    func interrupt() async throws { throw unsupported("中断") }
    func loadModelOptions() async throws -> [AgentModelOption] { throw unsupported("モデルの取得") }
    func loadSkills() async throws -> [AgentSkill] { throw unsupported("スキルの取得") }
    func loadStatus() async throws -> [AgentContent] { throw unsupported("利用状況の取得") }
    func changeModel(_ option: AgentModelOption) async throws { throw unsupported("モデルの変更") }
    func respond(to requestID: String, with response: AgentResponse) async throws { throw unsupported("承認・質問への応答") }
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
        guard method == "session/update", let sessionID, params["sessionId"] as? String == sessionID,
              let update = params["update"] as? [String: Any], update["sessionUpdate"] as? String == "agent_message_chunk",
              let content = update["content"] as? [String: Any], content["type"] as? String == "text",
              let text = content["text"] as? String else { return }
        answer?.append(text)
    }

    private func finish(_ event: AgentEvent) {
        guard let answer else { return }
        self.answer = nil
        promptTask = nil
        if case .completed = event, !answer.isEmpty {
            emitter.yield(.output(.message(AgentMessage(id: UUID().uuidString, role: .answer, title: "回答",
                                                        content: .markdown(answer), status: .completed))))
        }
        emitter.yield(event)
    }
}

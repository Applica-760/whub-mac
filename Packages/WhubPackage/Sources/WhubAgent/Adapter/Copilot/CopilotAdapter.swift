import Foundation

@MainActor
final class CopilotAdapter: AgentAdapter {
    typealias Incoming = CopilotClient.Incoming

    private enum Connection {
        case idle, connecting, connected(directory: URL), closed
    }

    private enum Session {
        case none, prepared(String), active(String)

        var id: String? {
            switch self {
            case .none: nil
            case .prepared(let id), .active(let id): id
            }
        }

        var isActive: Bool {
            if case .active = self { return true }
            return false
        }
    }

    private struct Turn {
        var plainAnswer: String? = ""
        var tools: [String: AgentToolUse] = [:]
        var inFlightPrompt = false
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
    private var session = Session.none
    private var supportsSteering = false
    private var supportsImages = true
    private var modelOptions: [AgentModelOption] = []
    private var selectedModelOption: AgentModelOption?
    private var effortConfigID = "reasoning_effort"
    private var skillsBySession: [String: [AgentSkill]] = [:]
    private var usageBySession: [String: (used: Int, size: Int)] = [:]
    private var replay: (sessionID: String, updates: [[String: Any]])?
    private var turn: Turn?
    private var promptTask: Task<Void, Never>?
    private var pendingRequests: [String: PendingRequest] = [:]

    convenience init(executable: String? = nil) {
        self.init(client: CopilotClient(executable: executable))
    }

    convenience init(start: @escaping CopilotClient.Start, write: @escaping CopilotClient.Write) {
        self.init(client: CopilotClient(start: start, write: write))
    }

    init(client: CopilotClient) {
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
            let steering = (initialized["_meta"] as? [String: Any])?["steering"] as? [String: Any]
            supportsSteering = steering?["supported"] as? Bool == true
            let capabilities = initialized["agentCapabilities"] as? [String: Any]
            let promptCapabilities = capabilities?["promptCapabilities"] as? [String: Any]
            supportsImages = promptCapabilities?["image"] as? Bool ?? true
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
        guard turn == nil, replay == nil else { throw AgentError(.conflict, "Copilotの会話は実行中です。") }
        let skills = session.id.flatMap { skillsBySession[$0] } ?? []
        let prompt = try CopilotMapping.prompt(input, skills: skills, supportsImages: supportsImages)
        turn = Turn()
        promptTask = Task { [weak self] in
            await self?.runPrompt(prompt, directory: directory)
        }
    }

    func close() {
        connection = .closed
        promptTask?.cancel()
        promptTask = nil
        session = .none
        supportsSteering = false
        supportsImages = true
        modelOptions.removeAll()
        selectedModelOption = nil
        effortConfigID = "reasoning_effort"
        skillsBySession.removeAll()
        usageBySession.removeAll()
        replay = nil
        turn = nil
        pendingRequests.removeAll()
        client.close()
        emitter.finish()
    }

    func interrupt() async throws {
        turn?.stopRequested = true
        guard case .active(let sessionID) = session else { return }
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

    func loadHistory(cursor: String?) async throws -> AgentHistoryPage {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        var params: [String: Any] = ["cwd": directory.path]
        if let cursor { params["cursor"] = cursor }
        let result = try await client.request("session/list", params)
        return try CopilotMapping.historyPage(result)
    }

    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        guard !session.isActive, turn == nil, replay == nil,
              entry.directory == directory.path, !entry.id.isEmpty else {
            throw AgentError(.conflict, "履歴は空のセッションで元の作業ディレクトリから再開してください。")
        }
        if case .prepared(let preparedID) = session {
            _ = try? await client.request("session/close", ["sessionId": preparedID])
            session = .none
            skillsBySession.removeValue(forKey: preparedID)
            usageBySession.removeValue(forKey: preparedID)
        }
        replay = (sessionID: entry.id, updates: [])
        defer { replay = nil }
        let result = try await client.request("session/load", [
            "sessionId": entry.id, "cwd": directory.path, "mcpServers": [],
        ])
        guard case .connected = connection else { throw CancellationError() }
        if let loadedID = result["sessionId"] as? String, loadedID != entry.id {
            throw AgentError(.adapterFailed, "再開した会話のIDが一致しませんでした。")
        }
        let exchanges = CopilotMapping.exchanges(replay?.updates ?? [], skills: skillsBySession[entry.id] ?? [])
        applyModelCatalog(result["configOptions"])
        session = .active(entry.id)
        emitter.yield(.conversationIDChanged(entry.id))
        return AgentHistorySnapshot(entry: entry, exchanges: exchanges, selectedModelOption: selectedModelOption)
    }

    func sendAdditionalInput(_ input: [AgentInput]) async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        guard supportsSteering else { throw unsupported("追送") }
        guard let turn, !turn.stopRequested, turn.inFlightPrompt, let id = session.id else {
            throw AgentError(.conflict, "追加送信できる実行がありません。")
        }
        let prompt = try CopilotMapping.prompt(input, skills: skillsBySession[id] ?? [], supportsImages: supportsImages)
        let result = try await client.request("_session/steering", ["sessionId": id, "prompt": prompt])
        guard result["outcome"] as? String == "injected" else {
            throw AgentError(.conflict, "実行中の依頼へ追送できませんでした。")
        }
    }

    func loadSkills() async throws -> [AgentSkill] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        let id = try await prepareSession(directory: directory)
        return skillsBySession[id] ?? []
    }

    func loadModelOptions() async throws -> [AgentModelOption] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        _ = try await prepareSession(directory: directory)
        guard !modelOptions.isEmpty else {
            throw AgentError(.adapterFailed, "Copilotのモデル一覧を取得できませんでした。")
        }
        if let selectedModelOption { emitter.yield(.modelOptionChanged(selectedModelOption)) }
        return modelOptions
    }

    func loadStatus() async throws -> [AgentContent] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        let id = try await prepareSession(directory: directory)
        return [.code(CopilotMapping.statusText(usage: usageBySession[id]))]
    }

    func changeModel(_ option: AgentModelOption) async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Copilotに接続されていません。")
        }
        guard turn == nil, let id = session.id,
              let target = modelOptions.first(where: { $0.id == option.id }) else {
            throw AgentError(.invalidInput, "現在選択できるモデルを指定してください。")
        }
        if target.modelID != selectedModelOption?.modelID {
            let result = try await client.request("session/set_config_option", [
                "sessionId": id, "configId": "model", "value": target.modelID,
            ])
            applyModelCatalog(result["configOptions"])
        }
        if let effort = target.effort, effort != selectedModelOption?.effort {
            let result = try await client.request("session/set_config_option", [
                "sessionId": id, "configId": effortConfigID, "value": effort,
            ])
            selectedModelOption = CopilotMapping.selectedModelOption(from: result["configOptions"], in: modelOptions)
        }
        if let selectedModelOption { emitter.yield(.modelOptionChanged(selectedModelOption)) }
    }

    private func unsupported(_ operation: String) -> AgentError {
        AgentError(.unsupported, "Copilotは現在、\(operation)に対応していません。")
    }
}

private extension CopilotAdapter {
    func prepareSession(directory: URL) async throws -> String {
        if let id = session.id { return id }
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
        session = .prepared(id)
        applyModelCatalog(created["configOptions"])
        return id
    }

    func applyModelCatalog(_ configOptions: Any?) {
        guard let catalog = CopilotMapping.modelCatalog(configOptions) else { return }
        modelOptions = catalog.options
        selectedModelOption = catalog.selected
        if let id = catalog.effortConfigID { effortConfigID = id }
    }

    func runPrompt(_ prompt: [[String: String]], directory: URL) async {
        do {
            let id = try await prepareSession(directory: directory)
            if turn?.stopRequested == true {
                finish(.interrupted)
                return
            }
            if case .prepared = session {
                session = .active(id)
                emitter.yield(.conversationIDChanged(id))
            }
            turn?.inFlightPrompt = true
            let result = try await client.request("session/prompt", [
                "sessionId": id, "prompt": prompt,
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

    func receive(_ method: String, params: [String: Any]) {
        guard case .connected = connection, let updateSessionID = params["sessionId"] as? String else { return }
        switch method {
        case "session/update":
            guard let update = params["update"] as? [String: Any] else { return }
            receiveUpdate(update, sessionID: updateSessionID)
        case "github.com/copilot/sessionEvent":
            guard turn != nil, updateSessionID == session.id, params["agentId"] == nil,
                  params["type"] as? String == "assistant.message",
                  let data = params["data"] as? [String: Any], let message = CopilotMapping.message(data) else { return }
            turn?.plainAnswer = nil
            emitter.yield(.output(.message(message)))
        default:
            break
        }
    }

    func receiveUpdate(_ update: [String: Any], sessionID: String) {
        switch update["sessionUpdate"] as? String {
        case "usage_update":
            if let usage = CopilotMapping.usage(from: update) { usageBySession[sessionID] = usage }
        case "available_commands_update":
            if let skills = CopilotMapping.skills(from: update) { skillsBySession[sessionID] = skills }
        default:
            if let currentReplay = replay, sessionID == currentReplay.sessionID {
                replay?.updates.append(update)
            } else if turn != nil, sessionID == session.id {
                receiveTurnUpdate(update)
            }
        }
    }

    func receiveTurnUpdate(_ update: [String: Any]) {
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

    func receiveRequest(_ method: String, params: [String: Any], id: Any) -> Bool {
        guard turn != nil, let sessionID = session.id, params["sessionId"] as? String == sessionID,
              let mapped = CopilotMapping.request(method: method, params: params, rpcID: id) else { return false }
        pendingRequests[mapped.request.id] = PendingRequest(rpcID: id, reply: mapped.reply, request: mapped.request)
        emitter.yield(.output(.request(mapped.request)))
        return true
    }

    func finish(_ event: AgentEvent) {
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

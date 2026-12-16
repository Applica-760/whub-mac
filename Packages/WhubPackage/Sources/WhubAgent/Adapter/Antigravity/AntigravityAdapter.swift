import Foundation

@MainActor
final class AntigravityAdapter: AgentAdapter {
    let kind = AgentKind.antigravity
    let events: AsyncStream<AgentEvent>

    private enum Connection {
        case idle, connecting, connected(directory: String), closed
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
        let answerID = UUID().uuidString
        var markdown = ""
        var toolUses: [String: AgentToolUse] = [:]
        var inFlightPrompts = 0
        var stopRequested = false

        func output(status: AgentExecutionStatus) -> AgentEvent {
            .output(.message(AgentMessage(id: answerID, role: .answer, title: "回答",
                                          content: .markdown(markdown), status: status)))
        }
    }

    private struct PendingRequest {
        let rpcID: Any
        let reply: AntigravityMapping.ReplyContext
        var request: AgentRequest
    }

    private let client: AntigravityClient
    private let emitter: AsyncStream<AgentEvent>.Continuation
    private var connection = Connection.idle
    private var session = Session.none
    private var prepareTask: Task<String, any Error>?
    private var modelOptions: [AgentModelOption] = []
    private var selectedModelOption: AgentModelOption?
    private var skillsBySession: [String: [AgentSkill]] = [:]
    private var usageBySession: [String: (used: Int, size: Int)] = [:]
    private var replay: (sessionID: String, updates: [[String: Any]])?
    private var turn: Turn?
    private var promptTasks: [Task<Void, Never>] = []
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
            try Task.checkCancellation()
            guard case .connecting = connection else { throw CancellationError() }
            connection = .connected(directory: cwd.path)
        } catch {
            close()
            throw error
        }
    }

    func send(_ input: [AgentInput]) async throws {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard turn == nil, replay == nil else { throw AgentError(.conflict, "Antigravityの会話は実行中です。") }
        let skills = session.id.flatMap { skillsBySession[$0] } ?? []
        let prompt = try AntigravityMapping.prompt(input, skills: skills)
        let active = Turn()
        turn = active
        promptTasks = [Task { [weak self] in
            await self?.runPrompt(prompt, directory: directory, turnID: active.answerID)
        }]
    }

    func sendAdditionalInput(_ input: [AgentInput]) async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard var active = turn, !active.stopRequested, active.inFlightPrompts > 0, let sessionID = session.id else {
            throw AgentError(.conflict, "追加送信できる実行がありません。")
        }
        let prompt = try AntigravityMapping.prompt(input, skills: skillsBySession[sessionID] ?? [])
        active.inFlightPrompts += 1
        turn = active
        let turnID = active.answerID
        promptTasks.append(Task { [weak self] in
            await self?.executePrompt(prompt, sessionID: sessionID, turnID: turnID)
        })
    }

    func interrupt() async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard var active = turn else { return }
        active.stopRequested = true
        turn = active
        guard active.inFlightPrompts > 0, let sessionID = session.id else { return }
        do {
            try client.notify("session/cancel", ["sessionId": sessionID])
        } catch {
            if turn?.answerID == active.answerID { turn?.stopRequested = false }
            throw error
        }
    }

    func respond(to requestID: String, with response: AgentResponse) async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard let pending = pendingRequests[requestID] else {
            throw AgentError(.notFound, "未回答の要求を確認できませんでした。")
        }
        let mapped = try AntigravityMapping.response(response, reply: pending.reply)
        try client.respond(id: pending.rpcID, result: mapped.result)
        resolve(requestID, outcome: mapped.outcome)
    }

    func loadModelOptions() async throws -> [AgentModelOption] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        if session.id == nil {
            _ = try await prepareSession(directory: directory)
        }
        guard !modelOptions.isEmpty else {
            throw AgentError(.adapterFailed, "Antigravityのモデル一覧を取得できませんでした。")
        }
        if let selectedModelOption {
            emitter.yield(.modelOptionChanged(selectedModelOption))
        }
        return modelOptions
    }

    func changeModel(_ option: AgentModelOption) async throws {
        guard case .connected = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard turn == nil, let sessionID = session.id,
              let target = modelOptions.first(where: { $0.id == option.id }) else {
            throw AgentError(.invalidInput, "現在選択できるモデルを指定してください。")
        }
        if target.modelID != selectedModelOption?.modelID {
            let result = try await client.request("session/set_config_option", [
                "sessionId": sessionID, "configId": "model", "value": target.modelID,
            ])
            selectedModelOption = AntigravityMapping.selectedModelOption(from: result["configOptions"], in: modelOptions)
        }
        if let effort = target.effort, effort != selectedModelOption?.effort {
            let result = try await client.request("session/set_config_option", [
                "sessionId": sessionID, "configId": "thought_level", "value": effort,
            ])
            selectedModelOption = AntigravityMapping.selectedModelOption(from: result["configOptions"], in: modelOptions)
        }
        if let selectedModelOption {
            emitter.yield(.modelOptionChanged(selectedModelOption))
        }
    }

    func loadSkills() async throws -> [AgentSkill] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        let sessionID = try await prepareSession(directory: directory)
        let deadline = ContinuousClock.now + .milliseconds(500)
        while skillsBySession[sessionID] == nil, case .connected = connection, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return skillsBySession[sessionID] ?? []
    }

    func loadStatus() async throws -> [AgentContent] {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        let sessionID = try await prepareSession(directory: directory)
        return [.code(AntigravityMapping.statusText(usage: usageBySession[sessionID]))]
    }

    func loadHistory(cursor: String?) async throws -> AgentHistoryPage {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        var params: [String: Any] = ["cwd": directory]
        if let cursor { params["cursor"] = cursor }
        let result = try await client.request("session/list", params)
        return try AntigravityMapping.historyPage(result)
    }

    func resume(_ entry: AgentHistoryEntry) async throws -> AgentHistorySnapshot {
        guard case .connected(let directory) = connection else {
            throw AgentError(.closed, "Antigravityに接続されていません。")
        }
        guard !session.isActive, turn == nil, replay == nil,
              entry.directory == directory,
              !entry.id.isEmpty else {
            throw AgentError(.conflict, "履歴は空のセッションで元の作業ディレクトリから再開してください。")
        }
        prepareTask?.cancel()
        prepareTask = nil
        if case .prepared(let preparedID) = session {
            _ = try? await client.request("session/close", ["sessionId": preparedID])
            session = .none
            skillsBySession.removeValue(forKey: preparedID)
            usageBySession.removeValue(forKey: preparedID)
        }
        replay = (sessionID: entry.id, updates: [])
        defer { replay = nil }
        let result = try await client.request("session/load", [
            "sessionId": entry.id,
            "cwd": directory,
            "mcpServers": [],
        ])
        guard case .connected = connection else { throw CancellationError() }
        if let loadedID = result["sessionId"] as? String, loadedID != entry.id {
            throw AgentError(.adapterFailed, "再開した会話のIDが一致しませんでした。")
        }
        try await acceptWorkspaceEditsIfAvailable(in: result, sessionID: entry.id)
        let exchanges = AntigravityMapping.exchanges(replay?.updates ?? [])
        applyModelCatalog(result)
        session = .active(entry.id)
        emitter.yield(.conversationIDChanged(entry.id))
        return AgentHistorySnapshot(entry: entry, exchanges: exchanges, selectedModelOption: selectedModelOption)
    }

    private func prepareSession(directory: String) async throws -> String {
        if let existing = session.id { return existing }
        if let inFlight = prepareTask {
            let id = try await inFlight.value
            try Task.checkCancellation()
            guard case .connected = connection else { throw CancellationError() }
            return id
        }
        let task = Task<String, any Error> {
            let created = try await client.request("session/new", ["cwd": directory, "mcpServers": []])
            try Task.checkCancellation()
            guard case .connected = connection else { throw CancellationError() }
            guard let newID = created["sessionId"] as? String, !newID.isEmpty else {
                throw AgentError(.adapterFailed, "AntigravityのセッションIDを取得できませんでした。")
            }
            try await acceptWorkspaceEditsIfAvailable(in: created, sessionID: newID)
            session = .prepared(newID)
            applyModelCatalog(created)
            return newID
        }
        prepareTask = task
        defer { if prepareTask == task { prepareTask = nil } }
        let id = try await task.value
        try Task.checkCancellation()
        guard case .connected = connection else { throw CancellationError() }
        return id
    }

    private func acceptWorkspaceEditsIfAvailable(in result: [String: Any], sessionID: String) async throws {
        let acceptEdits = "accept-edits"
        guard let configOptions = result["configOptions"] as? [[String: Any]],
              let mode = configOptions.first(where: { $0["category"] as? String == "mode" }),
              mode["currentValue"] as? String == "default",
              let configID = mode["id"] as? String,
              let options = mode["options"] as? [[String: Any]],
              options.contains(where: { $0["value"] as? String == acceptEdits }) else { return }

        _ = try await client.request("session/set_config_option", [
            "sessionId": sessionID, "configId": configID, "value": acceptEdits,
        ])
        try Task.checkCancellation()
        guard case .connected = connection else { throw CancellationError() }
    }

    private func applyModelCatalog(_ result: [String: Any]) {
        guard let catalog = AntigravityMapping.modelCatalog(result) else { return }
        modelOptions = catalog.options
        selectedModelOption = catalog.selected
    }

    private func runPrompt(_ prompt: [[String: String]], directory: String, turnID: String) async {
        guard let active = turn, active.answerID == turnID else { return }
        if active.stopRequested {
            finish(.interrupted, status: .interrupted)
            return
        }
        do {
            let activeSessionID = try await prepareSession(directory: directory)
            guard var current = turn, current.answerID == turnID else { return }
            if !session.isActive {
                session = .active(activeSessionID)
                emitter.yield(.conversationIDChanged(activeSessionID))
            }
            if current.stopRequested {
                finish(.interrupted, status: .interrupted)
                return
            }
            current.inFlightPrompts += 1
            turn = current
            await executePrompt(prompt, sessionID: activeSessionID, turnID: turnID)
        } catch {
            guard turn?.answerID == turnID else { return }
            finish(.failed(error.localizedDescription), status: .failed)
        }
    }

    private func executePrompt(_ prompt: [[String: String]], sessionID: String, turnID: String) async {
        do {
            try Task.checkCancellation()
            let result = try await client.request("session/prompt", ["sessionId": sessionID, "prompt": prompt], timeout: nil)
            guard var current = turn, current.answerID == turnID else { return }
            current.inFlightPrompts -= 1
            turn = current
            switch result["stopReason"] as? String {
            case "end_turn":
                if current.inFlightPrompts == 0 { finish(.completed, status: .completed) }
            case "cancelled": finish(.interrupted, status: .interrupted)
            case let reason?: finish(.failed("Antigravityが回答を終了しました（\(reason)）。"), status: .failed)
            case nil: finish(.failed("Antigravityの終了理由を確認できませんでした。"), status: .failed)
            }
        } catch {
            guard turn?.answerID == turnID else { return }
            finish(.failed(error.localizedDescription), status: .failed)
        }
    }

    private func receive(_ method: String, params: [String: Any], requestID: Any? = nil) {
        guard case .connected = connection else { return }
        if requestID == nil, method == "session/update",
           let updateSessionID = params["sessionId"] as? String,
           let update = params["update"] as? [String: Any] {
            switch update["sessionUpdate"] as? String {
            case "available_commands_update":
                if let loaded = AntigravityMapping.skills(from: update) { skillsBySession[updateSessionID] = loaded }
                return
            case "usage_update":
                if let updated = AntigravityMapping.usage(from: update) {
                    usageBySession[updateSessionID] = updated
                }
                return
            default:
                break
            }
            if let currentReplay = replay, updateSessionID == currentReplay.sessionID {
                replay?.updates.append(update)
                return
            }
        }
        guard let sessionID = session.id else { return }
        if let requestID {
            do {
                guard turn != nil, params["sessionId"] == nil || params["sessionId"] as? String == sessionID else {
                    throw AgentError(.adapterFailed, "要求の対象となる実行を確認できませんでした。")
                }
                let parsed = try AntigravityMapping.request(method: method, params: params, rpcID: requestID)
                guard pendingRequests[parsed.request.id] == nil else { return }
                pendingRequests[parsed.request.id] = PendingRequest(rpcID: requestID, reply: parsed.reply, request: parsed.request)
                emitter.yield(.output(.request(parsed.request)))
            } catch {
                do { try client.rejectUnsupported(id: requestID, method: method) }
                catch { finish(.failed(error.localizedDescription), status: .failed) }
            }
            return
        }
        guard method == "session/update",
              params["sessionId"] as? String == sessionID,
              let update = params["update"] as? [String: Any] else { return }

        guard var active = turn else { return }

        let event: AgentEvent
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let text = AntigravityMapping.textContent(update), !text.isEmpty else { return }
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
        promptTasks.forEach { $0.cancel() }
        promptTasks.removeAll()
        if !active.markdown.isEmpty { emitter.yield(active.output(status: status)) }
        emitter.yield(event)
    }

    func close() {
        connection = .closed
        session = .none
        prepareTask?.cancel()
        prepareTask = nil
        modelOptions.removeAll()
        selectedModelOption = nil
        skillsBySession.removeAll()
        usageBySession.removeAll()
        replay = nil
        pendingRequests.removeAll()
        turn = nil
        promptTasks.forEach { $0.cancel() }
        promptTasks.removeAll()
        client.close()
        emitter.finish()
    }
}

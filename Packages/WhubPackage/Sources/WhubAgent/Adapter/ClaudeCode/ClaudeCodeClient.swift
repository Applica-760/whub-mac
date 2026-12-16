import Foundation

@MainActor
final class ClaudeCodeClient {
    private let process: AgentProcess
    private let writeOverride: (@MainActor ([String: Any]) throws -> Void)?
    private var simulatedConnected = false
    private var connectedDirectory: URL?

    init(executable: String? = nil, write: (@MainActor ([String: Any]) throws -> Void)? = nil) {
        writeOverride = write
        process = AgentProcess(.init(name: "Claude Code", executableName: "claude", executable: executable,
                                     arguments: ["-p", "--verbose", "--input-format", "stream-json",
                                                 "--output-format", "stream-json", "--include-partial-messages",
                                                 "--permission-prompts", "host", "--permission-prompt-tool", "stdio"]))
        process.onLine = { [weak self] line in
            try self?.receive(line)
        }
        process.onExit = { [weak self] message in self?.fail(message) }
    }

    var onEvent: (([String: Any]) -> Void)?
    var onAdditionalInputAccepted: ((String) -> Void)?
    var onDisconnect: ((String) -> Void)?
    private var connecting: Task<Void, Error>?
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var pendingQueued: [String: CheckedContinuation<Void, Error>] = [:]
    private var timeouts: [String: Task<Void, Never>] = [:]
    private(set) var initialization: [String: Any] = [:]
    private var resumedSessionID: String?
    var isConnected: Bool { writeOverride != nil ? simulatedConnected : process.isRunning }

    func connect(directory: String, resuming sessionID: String? = nil) async throws {
        if let connecting { try await connecting.value }
        let cwd = URL(fileURLWithPath: directory).standardizedFileURL
        let currentDirectory = writeOverride != nil ? connectedDirectory : process.directory?.standardizedFileURL
        guard !isConnected || currentDirectory != cwd
                || (sessionID != nil && sessionID != resumedSessionID) else { return }
        disconnect()
        let task = Task { try await startConnection(directory: cwd, resuming: sessionID) }
        connecting = task
        defer { connecting = nil }
        try await task.value
    }

    private func startConnection(directory: URL, resuming sessionID: String?) async throws {
        if writeOverride == nil {
            try await process.start(directory: directory, arguments: sessionID.map { ["--resume", $0] } ?? [])
        } else {
            simulatedConnected = true
        }
        connectedDirectory = directory
        resumedSessionID = sessionID
        do {
            initialization = try await request("initialize")
        } catch {
            disconnect()
            throw error
        }
    }

    func request(_ subtype: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        guard isConnected else { throw AgentError(.adapterFailed, "Claude Codeに接続されていません。") }
        let id = UUID().uuidString
        var request = params
        request["subtype"] = subtype
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try write(["type": "control_request", "request_id": id, "request": request])
                timeouts[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.fail("Claude Codeの応答が60秒以内に届きませんでした。再接続してください。")
                }
            } catch {
                pending.removeValue(forKey: id)?.resume(throwing: error)
            }
        }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError(.adapterFailed, "Claude Codeから不正な制御応答を受信しました。")
        }
        return result
    }

    @discardableResult
    func send(_ content: [[String: Any]], uuid: String = UUID().uuidString) throws -> String {
        try write(["type": "user", "uuid": uuid, "message": ["role": "user", "content": content]])
        return uuid
    }

    func sendAndWaitForQueued(_ content: [[String: Any]]) async throws {
        guard isConnected else { throw AgentError(.adapterFailed, "Claude Codeに接続されていません。") }
        let uuid = UUID().uuidString
        try await withCheckedThrowingContinuation { continuation in
            pendingQueued[uuid] = continuation
            do {
                _ = try send(content, uuid: uuid)
            } catch {
                pendingQueued.removeValue(forKey: uuid)?.resume(throwing: error)
            }
        }
    }

    func failPendingQueued(_ error: any Error) {
        let waiting = pendingQueued.values
        pendingQueued.removeAll()
        for continuation in waiting { continuation.resume(throwing: error) }
    }

    func respond(requestID: String, response: [String: Any]) throws {
        try write(["type": "control_response",
                   "response": ["subtype": "success", "request_id": requestID, "response": response]])
    }

    func rejectUnsupported(requestID: String) throws {
        try write(["type": "control_response",
                   "response": ["subtype": "error", "request_id": requestID,
                                "error": "This request is not supported by the whub MVP client."]])
    }

    func receive(_ line: Data) throws {
        guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw AgentError(.adapterFailed, "Claude Codeから不正な応答を受信しました。")
        }
        receive(message)
    }

    private func write(_ message: [String: Any]) throws {
        if let writeOverride {
            guard simulatedConnected else { throw AgentError(.adapterFailed, "Claude Codeに接続されていません。") }
            try writeOverride(message)
            return
        }
        try process.write(message)
    }

    private func receive(_ message: [String: Any]) {
        if message["type"] as? String == "command_lifecycle",
           let commandUUID = message["command_uuid"] as? String,
           let state = message["state"] as? String,
           ["queued", "started"].contains(state),
           let continuation = pendingQueued.removeValue(forKey: commandUUID) {
            onAdditionalInputAccepted?(commandUUID)
            continuation.resume()
        }
        if message["type"] as? String == "control_response", let response = message["response"] as? [String: Any],
           let id = response["request_id"] as? String, let continuation = pending.removeValue(forKey: id) {
            timeouts.removeValue(forKey: id)?.cancel()
            if response["subtype"] as? String == "error" {
                continuation.resume(throwing: AgentError(.adapterFailed, response["error"] as? String ?? "Claude Codeの要求が失敗しました。"))
            } else {
                do {
                    continuation.resume(returning: try JSONSerialization.data(withJSONObject: response["response"] as? [String: Any] ?? [:]))
                } catch { continuation.resume(throwing: error) }
            }
        } else {
            onEvent?(message)
        }
    }

    private func fail(_ message: String) {
        disconnect(reason: message)
        onDisconnect?(message)
    }

    func disconnect(reason: String = "Claude Code接続を終了しました。") {
        process.stop()
        simulatedConnected = false
        connectedDirectory = nil
        initialization = [:]
        resumedSessionID = nil
        for task in timeouts.values { task.cancel() }
        timeouts.removeAll()
        let waiting = pending.values
        pending.removeAll()
        for continuation in waiting { continuation.resume(throwing: AgentError(.adapterFailed, reason)) }
        failPendingQueued(AgentError(.adapterFailed, reason))
    }
}

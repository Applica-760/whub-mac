import Foundation

@MainActor
final class AntigravityClient {
    typealias NotificationHandler = @MainActor (String, [String: Any]) -> Void
    typealias Request = @MainActor (String, [String: Any], NotificationHandler) async throws -> [String: Any]

    var onEvent: (@MainActor (String, [String: Any], Any?) -> Void)?
    var onDisconnect: ((String) -> Void)?

    private struct PendingRequest {
        let continuation: CheckedContinuation<Data, any Error>
        let timeout: Task<Void, Never>?
    }

    private let process: AgentProcess
    private let requestOverride: Request?
    private let writeOverride: (@MainActor ([String: Any]) throws -> Void)?
    private var nextID = 0
    private var pending: [Int: PendingRequest] = [:]

    init(executable: String? = nil,
         request: Request? = nil,
         write: (@MainActor ([String: Any]) throws -> Void)? = nil) {
        process = AgentProcess(.init(name: "Antigravity", executableName: "agy", executable: executable,
                                     arguments: ["acp"]))
        requestOverride = request
        writeOverride = write
        process.onLine = { [weak self] line in
            try self?.receive(line)
        }
        process.onExit = { [weak self] message in
            self?.disconnect(reason: message)
        }
    }

    func connect(directory: URL) async throws {
        if requestOverride == nil { try await process.start(directory: directory) }
        let result = try await request("initialize", ["protocolVersion": 1, "clientCapabilities": [String: Any]()])
        guard result["protocolVersion"] as? Int == 1 else {
            throw AgentError(.unsupported, "AntigravityとACP v1で接続できませんでした。")
        }
    }

    func request(_ method: String, _ params: [String: Any], timeout: Duration? = .seconds(60)) async throws -> [String: Any] {
        if let requestOverride {
            return try await requestOverride(method, params) { [weak self] method, params in
                self?.onEvent?(method, params, nil)
            }
        }
        guard process.isRunning else { throw AgentError(.closed, "Antigravityに接続されていません。") }
        nextID += 1
        let id = nextID
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            do {
                try process.write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
                let deadline = timeout.map { duration in
                    Task { [weak self] in
                        do { try await Task.sleep(for: duration) } catch { return }
                        self?.disconnect(reason: "Antigravityの \(method) への応答が期限内に届きませんでした。")
                    }
                }
                pending[id] = PendingRequest(continuation: continuation, timeout: deadline)
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError(.adapterFailed, "Antigravityの応答形式が不正です。")
        }
        return result
    }

    func notify(_ method: String, _ params: [String: Any]) async throws {
        if let requestOverride {
            _ = try await requestOverride(method, params) { [weak self] method, params in
                self?.onEvent?(method, params, nil)
            }
            return
        }
        try write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    func rejectUnsupported(id: Any, method: String) throws {
        try write(["jsonrpc": "2.0", "id": id,
                   "error": ["code": -32601, "message": "Unsupported client method: \(method)"]])
    }

    func close() {
        stop(reason: "Antigravityとの接続を終了しました。")
    }

    func receive(_ line: Data) throws {
        guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["jsonrpc"] as? String == "2.0" else {
            throw AgentError(.adapterFailed, "Antigravityから不正なACPメッセージを受信しました。")
        }
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            if let id = message["id"] {
                if let onEvent { onEvent(method, params, id) }
                else { try rejectUnsupported(id: id, method: method) }
            } else if message["params"] is [String: Any] {
                onEvent?(method, params, nil)
            }
            return
        }
        guard let id = message["id"] as? Int, let request = pending.removeValue(forKey: id) else { return }
        request.timeout?.cancel()
        if let error = message["error"] as? [String: Any] {
            let reason = error["message"] as? String ?? "AntigravityのACP要求が失敗しました。"
            request.continuation.resume(throwing: AgentError(.adapterFailed, reason))
        } else if let result = message["result"] as? [String: Any] {
            do { try request.continuation.resume(returning: JSONSerialization.data(withJSONObject: result)) }
            catch { request.continuation.resume(throwing: error) }
        } else {
            request.continuation.resume(throwing: AgentError(.adapterFailed, "Antigravityの応答に結果がありません。"))
        }
    }

    private func write(_ message: [String: Any]) throws {
        if let writeOverride {
            try writeOverride(message)
            return
        }
        guard process.isRunning else { throw AgentError(.closed, "Antigravityに接続されていません。") }
        try process.write(message)
    }

    private func disconnect(reason: String) {
        stop(reason: reason)
        onDisconnect?(reason)
    }

    private func stop(reason: String) {
        process.stop()
        let requests = pending.values
        pending.removeAll()
        for request in requests {
            request.timeout?.cancel()
            request.continuation.resume(throwing: AgentError(.adapterFailed, reason))
        }
    }
}

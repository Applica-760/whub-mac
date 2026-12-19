import Foundation

@MainActor
final class CopilotClient {
    typealias Incoming = @MainActor (Data) throws -> Void
    typealias Start = @MainActor (URL) async throws -> Void
    typealias Write = @MainActor ([String: Any], @escaping Incoming) throws -> Void

    struct RPCError: LocalizedError {
        let code: Int
        let message: String
        var errorDescription: String? { message }
    }

    private enum Transport {
        case process(AgentProcess)
        case injected(start: Start, write: Write)
    }

    private struct PendingRequest {
        let continuation: CheckedContinuation<Data, any Error>
        let timeout: Task<Void, Never>?
    }

    var onNotification: ((String, [String: Any]) -> Void)?
    var onRequest: ((String, [String: Any], Any) -> Bool)?
    var onDisconnect: ((String) -> Void)?
    private let transport: Transport
    private var nextID = 0
    private var pending: [Int: PendingRequest] = [:]

    init(executable: String?, headless: Bool = false) {
        let arguments = headless ? ["--headless", "--stdio", "--no-auto-update", "--disable-builtin-mcps"] : ["--acp"]
        let process = AgentProcess(.init(name: "Copilot", executableName: "copilot", executable: executable,
                                         arguments: arguments), framing: headless ? .contentLength : .line)
        transport = .process(process)
        process.onLine = { [weak self] line in try self?.receive(line) }
        process.onExit = { [weak self] reason in self?.disconnect(reason: reason) }
    }

    init(start: @escaping Start, write: @escaping Write) {
        transport = .injected(start: start, write: write)
    }

    func start(directory: URL) async throws {
        switch transport {
        case .process(let process): try await process.start(directory: directory)
        case .injected(let start, _): try await start(directory)
        }
    }

    func request(_ method: String, _ params: [String: Any], timeout: Duration? = .seconds(60)) async throws -> [String: Any] {
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let deadline = timeout.map { duration in
                Task { [weak self] in
                    do { try await Task.sleep(for: duration) } catch { return }
                    self?.disconnect(reason: "Copilotの \(method) への応答が期限内に届きませんでした。")
                }
            }
            pending[id] = PendingRequest(continuation: continuation, timeout: deadline)
            do {
                try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            } catch {
                complete(id, with: .failure(error))
            }
        }
        guard let message = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError(.adapterFailed, "Copilotの応答形式が不正です。")
        }
        if let error = message["error"] as? [String: Any],
           let code = error["code"] as? Int, let reason = error["message"] as? String {
            throw RPCError(code: code, message: reason)
        }
        guard let result = message["result"] as? [String: Any] else {
            throw AgentError(.adapterFailed, "Copilotの応答に結果がありません。")
        }
        return result
    }

    func notify(_ method: String, _ params: [String: Any]) throws {
        try write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    func respond(id: Any, result: [String: Any]) throws {
        try write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func close() {
        stop(reason: "Copilotとの接続を終了しました。")
    }

    private func receive(_ line: Data) throws {
        guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["jsonrpc"] as? String == "2.0" else {
            throw AgentError(.adapterFailed, "Copilotから不正なJSON-RPCメッセージを受信しました。")
        }
        if let method = message["method"] as? String {
            if let id = message["id"] {
                let params = message["params"] as? [String: Any] ?? [:]
                if onRequest?(method, params, id) != true {
                    try write(["jsonrpc": "2.0", "id": id,
                               "error": ["code": -32601, "message": "Unsupported client method: \(method)"]])
                }
            } else if let params = message["params"] as? [String: Any] {
                onNotification?(method, params)
            }
        } else if let id = message["id"] as? Int {
            complete(id, with: .success(line))
        }
    }

    private func write(_ message: [String: Any]) throws {
        switch transport {
        case .process(let process): try process.write(message)
        case .injected(_, let write): try write(message) { [weak self] line in try self?.receive(line) }
        }
    }

    private func complete(_ id: Int, with result: Result<Data, any Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout?.cancel()
        request.continuation.resume(with: result)
    }

    func disconnect(reason: String) {
        stop(reason: reason)
        onDisconnect?(reason)
    }

    private func stop(reason: String) {
        if case .process(let process) = transport { process.stop() }
        let error = AgentError(.adapterFailed, reason)
        for id in Array(pending.keys) { complete(id, with: .failure(error)) }
    }
}

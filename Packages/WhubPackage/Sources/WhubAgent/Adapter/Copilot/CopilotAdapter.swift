import Foundation

@MainActor
final class CopilotAdapter {
    typealias Incoming = @MainActor (Data) throws -> Void

    let events: AsyncStream<AgentEvent>
    private let emitter: AsyncStream<AgentEvent>.Continuation

    init(start: @escaping @MainActor (URL) async throws -> Void,
         write: @escaping @MainActor ([String: Any], Incoming) throws -> Void) {
        let stream = AsyncStream<AgentEvent>.makeStream()
        events = stream.stream
        emitter = stream.continuation
    }

    func connect(directory: String) async throws {
        throw AgentError(.unsupported, "CopilotのACP接続は未実装です。")
    }

    func send(_ input: [AgentInput]) async throws {
        throw AgentError(.unsupported, "Copilotへの送信は未実装です。")
    }

    func close() {
        emitter.finish()
    }
}

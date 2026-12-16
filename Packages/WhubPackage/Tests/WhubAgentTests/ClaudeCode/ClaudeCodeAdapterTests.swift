import Foundation
import Testing
@testable import WhubAgent

// CC-F-017：テキスト生成中の追送で result が2回返っても、全 command_uuid 完了まで同一ターンを維持し2通目を最終回答にする。
// CC-F-018：未実行・ターン終了後・停止要求中の追送は conflict エラーになり、追加の user メッセージを送信しない。
// 未作成：CC-F-017〜CC-F-018
@Suite @MainActor
struct ClaudeCodeAdapterTests {
    // CC-F-016：実行中にテキストを追送すると uuid 付きで送信され、queued で受理確定後に同一ターンで完了する。
    @Test(.timeLimit(.minutes(1)))
    func steersRunningTurnWithUUIDAndCompletesInSameTurn() async throws {
        var sentUsers: [[String: Any]] = []
        @MainActor final class Ref { var client: ClaudeCodeClient? }
        let ref = Ref()
        let client = ClaudeCodeClient(write: { message in
            if message["type"] as? String == "control_request", let id = message["request_id"] as? String {
                Self.enqueue(["type": "control_response",
                              "response": ["subtype": "success", "request_id": id, "response": [:]]], to: ref.client)
            } else if message["type"] as? String == "user" {
                sentUsers.append(message)
                if sentUsers.count == 2, let uuid = message["uuid"] as? String {
                    Self.enqueue(["type": "command_lifecycle", "command_uuid": uuid, "state": "queued"], to: ref.client)
                }
            }
        })
        ref.client = client
        let adapter = ClaudeCodeAdapter(client: client)
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("最初の指示")])
        let firstUUID = try #require(sentUsers.first?["uuid"] as? String)
        try await adapter.sendAdditionalInput([.text("追加指示")])

        // CC-F-016 基準：2通目の user メッセージに空でない uuid が付き、追加テキストが送信される。
        #expect(sentUsers.count == 2)
        let secondUUID = try #require(sentUsers[1]["uuid"] as? String)
        #expect(!secondUUID.isEmpty && secondUUID != firstUUID)
        let blocks = try #require((sentUsers[1]["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(blocks.first?["text"] as? String == "追加指示")

        let finished = Task { try await Self.waitForCompletion(adapter.events) }
        defer { finished.cancel() }
        for event: [String: Any] in [
            ["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "追加反映済み"]]]],
            ["type": "command_lifecycle", "command_uuid": secondUUID, "state": "completed"],
            ["type": "result", "is_error": false],
            ["type": "command_lifecycle", "command_uuid": firstUUID, "state": "completed"],
        ] {
            try client.receive(try JSONSerialization.data(withJSONObject: event))
        }

        // CC-F-016 基準：同一ターンで回答が完了し .completed イベントが届く。
        let answer = try #require(try await finished.value)
        #expect(answer.content == .markdown("追加反映済み") && answer.status == .completed)
    }

    private static func enqueue(_ object: [String: Any], to client: ClaudeCodeClient?) {
        guard let line = try? JSONSerialization.data(withJSONObject: object) else { return }
        Task { @MainActor in try? client?.receive(line) }
    }

    private static func waitForCompletion(_ events: AsyncStream<AgentEvent>) async throws -> AgentMessage? {
        var lastAnswer: AgentMessage?
        for await event in events {
            if case .output(.message(let message)) = event, message.role == .answer { lastAnswer = message }
            if case .completed = event { return lastAnswer }
            if case .failed(let message) = event { throw AgentError(.adapterFailed, message) }
        }
        return nil
    }
}

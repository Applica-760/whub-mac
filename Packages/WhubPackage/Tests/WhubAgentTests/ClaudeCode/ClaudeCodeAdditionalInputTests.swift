import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
final class ClaudeCodeAdditionalInputTests {
    private var sentUsers: [[String: Any]] = []
    private lazy var client = ClaudeCodeClient(write: { [unowned self] in try self.write($0) })

    private func write(_ message: [String: Any]) throws {
        if message["type"] as? String == "control_request", let id = message["request_id"] as? String {
            let response: [String: Any] = ["subtype": "success", "request_id": id, "response": [:]]
            let line = try JSONSerialization.data(withJSONObject: ["type": "control_response", "response": response])
            Task { @MainActor in
                do { try client.receive(line) } catch { Issue.record(error) }
            }
        } else if message["type"] as? String == "user" {
            sentUsers.append(message)
            let uuid = try #require(message["uuid"] as? String)
            try receive(["type": "command_lifecycle", "command_uuid": uuid, "state": "queued"])
        }
    }

    // CC-F-016：実行中にテキストを追送すると uuid 付きで送信され、queued で受理確定後に同一ターンで完了する。
    @Test(.timeLimit(.minutes(1)))
    func steersRunningTurnWithUUIDAndCompletesInSameTurn() async throws {
        let adapter = ClaudeCodeAdapter(client: client)
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("最初の指示")])
        let firstUUID = try #require(sentUsers.first?["uuid"] as? String)
        try await adapter.sendAdditionalInput([.text("追加指示")])

        // CC-F-016 基準：2通目の user メッセージに空でない uuid が付き、追加テキストが送信される。
        try #require(sentUsers.count == 2)
        let secondUUID = try #require(sentUsers[1]["uuid"] as? String)
        #expect(!secondUUID.isEmpty && secondUUID != firstUUID)
        let blocks = try #require((sentUsers[1]["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(blocks.first?["text"] as? String == "追加指示")

        for event: [String: Any] in [
            ["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "追加反映済み"]]]],
            ["type": "command_lifecycle", "command_uuid": secondUUID, "state": "completed"],
            ["type": "result", "is_error": false],
            ["type": "command_lifecycle", "command_uuid": firstUUID, "state": "completed"],
        ] {
            try receive(event)
        }

        // CC-F-016 基準：同一ターンで回答が完了し .completed イベントが届く。
        let answer = try #require(try await Self.waitForCompletion(adapter.events))
        #expect(answer.content == .markdown("追加反映済み") && answer.status == .completed)
    }

    // CC-F-017：テキスト生成中の追送で result が2回返っても、全 command_uuid 完了まで同一ターンを維持し2通目を最終回答にする。
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func keepsOneTurnAcrossTwoResults(additionalCompleted: Bool) async throws {
        let adapter = ClaudeCodeAdapter(client: client)
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("最初の指示")])
        let firstUUID = try #require(sentUsers.first?["uuid"] as? String)
        try receive(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m1"]]])
        try receive(["type": "stream_event", "event": ["type": "content_block_start", "index": 0,
                                                       "content_block": ["type": "text", "text": ""]]])
        try receive(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0,
                                                       "delta": ["type": "text_delta", "text": "最初"]]])
        try await adapter.sendAdditionalInput([.text("追加指示")])
        let secondUUID = try #require(sentUsers.last?["uuid"] as? String)
        try #require(secondUUID != firstUUID)

        try receive(["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "最初の回答"]]]])
        try receive(["type": "result", "is_error": false])
        try receive(["type": "command_lifecycle", "command_uuid": firstUUID, "state": "completed"])
        try receive(["type": "assistant", "message": ["id": "m2", "content": [["type": "text", "text": "追加反映済み"]]]])
        try receive(["type": "result", "is_error": false])
        if additionalCompleted {
            try receive(["type": "command_lifecycle", "command_uuid": secondUUID, "state": "completed"])
        }
        adapter.close()

        var messages: [String: AgentMessage] = [:]
        var completions = 0
        for await event in adapter.events {
            switch event {
            case .output(.message(let message)): messages[message.id] = message
            case .completed:
                completions += 1
                // CC-F-017 基準：ターン完了時の最終回答は追送を反映した2通目だけになる。
                let answers = messages.values.filter { $0.role == .answer }
                #expect(answers.map(\.content) == [.markdown("追加反映済み")])
                #expect(answers.first?.status == .completed)
            case .interrupted, .failed: Issue.record("追送したターンが中断または失敗した")
            default: break
            }
        }
        // CC-F-017 基準：追送分の完了通知が届くまでは完了せず、届いた後に1回だけ完了する。
        #expect(completions == (additionalCompleted ? 1 : 0))
    }

    enum TurnState { case idle, completed, stopping }

    // CC-F-018：未実行・ターン終了後・停止要求中の追送は conflict エラーになり、追加の user メッセージを送信しない。
    @Test(.timeLimit(.minutes(1)), arguments: [TurnState.idle, .completed, .stopping])
    func rejectsAdditionalInputWithoutSending(state: TurnState) async throws {
        let adapter = ClaudeCodeAdapter(client: client)
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        if state != .idle {
            try await adapter.send([.text("最初の指示")])
            let uuid = try #require(sentUsers.first?["uuid"] as? String)
            if state == .stopping {
                try await adapter.interrupt()
            } else {
                try receive(["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "回答"]]]])
                try receive(["type": "result", "is_error": false])
                try receive(["type": "command_lifecycle", "command_uuid": uuid, "state": "completed"])
                _ = try #require(try await Self.waitForCompletion(adapter.events))
            }
        }

        let count = sentUsers.count
        // CC-F-018 基準：追送を conflict で拒否し、CLIへ送った user メッセージが増えない。
        await #expect {
            try await adapter.sendAdditionalInput([.text("追加指示")])
        } throws: { ($0 as? AgentError)?.code == .conflict }
        #expect(sentUsers.count == count)
    }

    private func receive(_ event: [String: Any]) throws {
        try client.receive(JSONSerialization.data(withJSONObject: event))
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

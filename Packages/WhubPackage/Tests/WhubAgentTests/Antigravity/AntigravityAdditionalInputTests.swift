import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
final class AntigravityAdditionalInputTests {
    private let sessionID = "additional-input"
    private let started = AsyncStream<Void>.makeStream()
    private let releaseFirst = AsyncStream<Void>.makeStream()
    private let firstEnded = AsyncStream<Void>.makeStream()
    private var prompts: [[[String: String]]] = []
    private var before: [[String: Any]] = []
    private var after: [[String: Any]] = []
    private var blockSessionNew = false
    private lazy var adapter = AntigravityAdapter(client: AntigravityClient(
        request: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.request($0, $1, $2)
        },
        write: { _ in }
    ))

    // AG-F-022：回答開始前・生成中の追送では、最初の end_turn 後も元の回答と追送への回答を受け取れる。
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func receivesBothAnswersAfterFirstPromptEnds(streaming: Bool) async throws {
        defer { close() }
        if streaming { before = [text("最初の")] }
        after = [text(streaming ? "回答" : "最初の回答"), text("\n\n追送への回答")]

        try await start()
        try await adapter.sendAdditionalInput([.text("追加指示")])
        let outputs = try await collectTurn()

        // AG-F-022 基準：同じ会話に追加指示を一度だけ送り、元の回答の続きと追送への回答が順に残る。
        #expect(prompts == [[["type": "text", "text": "最初の指示"]], [["type": "text", "text": "追加指示"]]])
        let answers = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output, message.role == .answer else { return nil }
            return message
        }
        let answer = try #require(answers.last)
        #expect(answer.status == .completed)
        #expect(answer.content == .markdown("最初の回答\n\n追送への回答"))
        #expect(Set(answers.map(\.id)) == [answer.id])
    }

    // AG-F-023：ツール実行中の追送では、最初の end_turn 後のツール完了と追加指示を反映した回答を受け取れる。
    @Test(.timeLimit(.minutes(1)))
    func preservesToolCompletionAndFollowUpAnswer() async throws {
        defer { close() }
        before = [["sessionUpdate": "tool_call", "toolCallId": "t1", "title": "待機", "status": "in_progress"]]
        after = [
            ["sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed"],
            text("追送への回答"),
        ]
        try await start()
        try await adapter.sendAdditionalInput([.text("追加指示")])
        let outputs = try await collectTurn()

        // AG-F-023 基準：同じツールが実行中から完了に変わり、追送への回答が確定してからターンが終わる。
        let tools = outputs.compactMap { output -> AgentToolUse? in
            guard case .toolUse(let tool) = output else { return nil }
            return tool
        }
        #expect(tools.map(\.id) == ["t1", "t1"])
        #expect(tools.map(\.status) == [.running, .completed])
        let answers = outputs.compactMap { output -> AgentContent? in
            guard case .message(let message) = output, message.role == .answer, message.status == .completed else { return nil }
            return message.content
        }
        #expect(answers == [.markdown("追送への回答")])
    }

    enum TurnState { case idle, beforePrompt, completed, stopping }

    // AG-F-024：未実行・初回送信前・ターン終了後・停止要求中の追送は conflict エラーになり、追加の session/prompt を送信しない。
    @Test(.timeLimit(.minutes(1)), arguments: [TurnState.idle, .beforePrompt, .completed, .stopping])
    func rejectsAdditionalInputWithoutSending(state: TurnState) async throws {
        defer { close() }
        switch state {
        case .idle:
            try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        case .beforePrompt:
            blockSessionNew = true
            try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
            try await adapter.send([.text("最初の指示")])
        case .completed:
            try await start()
            releaseFirst.continuation.yield(())
            _ = try await collectTurn()
        case .stopping:
            try await start()
            try await adapter.interrupt()
        }

        let count = prompts.count
        // AG-F-024 基準：追送を conflict で拒否し、session/prompt の送信回数が増えない。
        await #expect {
            try await adapter.sendAdditionalInput([.text("追加指示")])
        } throws: { ($0 as? AgentError)?.code == .conflict }
        #expect(prompts.count == count)
    }

    private func start() async throws {
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("最初の指示")])
        try await wait(started.stream)
    }

    private func wait(_ stream: AsyncStream<Void>) async throws {
        var signals = stream.makeAsyncIterator()
        guard await signals.next() != nil else { throw CancellationError() }
    }

    private func request(_ method: String, _ params: [String: Any],
                         _ receive: AntigravityClient.Incoming) async throws -> [String: Any] {
        switch method {
        case "initialize": return ["protocolVersion": 1]
        case "session/new":
            if blockSessionNew { try await wait(releaseFirst.stream) }
            return ["sessionId": sessionID]
        case "session/prompt":
            try #require(params["sessionId"] as? String == sessionID)
            prompts.append(try #require(params["prompt"] as? [[String: String]]))
            if prompts.count == 1 {
                for update in before { try receive(line(update)) }
                started.continuation.yield(())
                try await wait(releaseFirst.stream)
                firstEnded.continuation.yield(())
            } else {
                try #require(prompts.count == 2)
                releaseFirst.continuation.yield(())
                try await wait(firstEnded.stream)
                for update in after { try receive(line(update)) }
            }
            return ["stopReason": "end_turn"]
        default: throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
        }
    }

    private func collectTurn() async throws -> [AgentOutput] {
        var outputs: [AgentOutput] = []
        for await event in adapter.events {
            switch event {
            case .output(let output): outputs.append(output)
            case .completed: return outputs
            case .failed(let reason): throw AgentError(.adapterFailed, reason)
            case .interrupted: throw AgentError(.adapterFailed, "ターンが中断された。")
            default: break
            }
        }
        throw AgentError(.adapterFailed, "ターンの完了前に接続が終了した。")
    }

    private func text(_ value: String) -> [String: Any] {
        ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": value]]
    }

    private func line(_ update: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "session/update",
            "params": ["sessionId": sessionID, "update": update],
        ])
    }

    private func close() {
        started.continuation.finish()
        releaseFirst.continuation.finish()
        firstEnded.continuation.finish()
        adapter.close()
    }
}

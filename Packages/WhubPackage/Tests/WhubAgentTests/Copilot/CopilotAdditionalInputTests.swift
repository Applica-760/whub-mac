import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotAdditionalInputTests {
    enum Stage: Sendable { case beforeResponse, generating, runningTool }
    enum TurnState: Sendable { case idle, beforePrompt, completed, stopping }

    // CP-F-012：回答開始前・生成中・ツール実行中に文章を追送しても、元の処理を止めずに同じ依頼に一度だけ加わる。
    @Test(.timeLimit(.minutes(1)), arguments: [Stage.beforeResponse, .generating, .runningTool])
    func steersTextWithoutReplacingRunningTurn(stage: Stage) async throws {
        let sessionID = "copilot-steering-text"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID, stage: stage)
        defer { adapter.close() }

        try await adapter.sendAdditionalInput([.text("追加の制約も反映して")])
        try acp.finishPrompt(after: try Self.completionUpdates(sessionID: sessionID, stage: stage))
        let outputs = try await collectTurn(adapter)

        // CP-F-012 基準：元のpromptを止めず新規promptも送らず、同じセッションへ _session/steering を1回だけ送る。
        #expect(acp.requests.filter { $0.method == "session/prompt" }.count == 1)
        #expect(acp.notifications.isEmpty)
        let steerings = acp.requests.filter { $0.method == "_session/steering" }
        #expect(steerings.count == 1)
        #expect(steerings[0].params["sessionId"] as? String == sessionID)
        #expect(steerings[0].params["prompt"] as? [[String: String]] == [["type": "text", "text": "追加の制約も反映して"]])
        if stage == .runningTool {
            let tools = outputs.compactMap { output -> AgentToolUse? in
                guard case .toolUse(let use) = output else { return nil }
                return use
            }
            #expect(tools.map(\.id) == ["tool-1", "tool-1"] && tools.map(\.status) == [.running, .completed])
        }
        #expect(outputs.contains {
            guard case .message(let message) = $0 else { return false }
            return message.role == .answer && message.content == .markdown("追加の制約を反映しました。")
        })
    }

    // CP-F-013：実行中に画像を追送すると、元の入力を残したまま同じ依頼で追加の画像を参照できる。
    @Test(.timeLimit(.minutes(1)))
    func steersAttachedImageInRunningTurn() async throws {
        let sessionID = "copilot-steering-image"
        let firstData = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02, 0x03, 0x04])
        let secondData = Data([0x89, 0x50, 0x4E, 0x47, 0x05, 0x06, 0x07, 0x08])
        let firstImage = try AgentImageAttachment(data: firstData, mediaType: "image/png")
        let secondImage = try AgentImageAttachment(data: secondData, mediaType: "image/png")
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(
            acp: acp, sessionID: sessionID, stage: .beforeResponse,
            initialInput: [.text("最初の画像"), .image(firstImage)]
        )
        defer { adapter.close() }

        try await adapter.sendAdditionalInput([.text("こちらも確認して"), .image(secondImage)])
        try acp.finishPrompt(after: [
            try CopilotTestACP.sessionEvent("assistant.message", data: [
                "messageId": "final-img", "content": "2枚の画像を確認しました。", "toolRequests": [],
            ], sessionID: sessionID),
        ])
        let outputs = try await collectTurn(adapter)

        // CP-F-013 基準：元のpromptを変えず、同じセッションへの _session/steering に追送テキストと画像を含める。
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.count == 1)
        let originalBlocks = try #require(prompts[0].params["prompt"] as? [[String: Any]])
        #expect(Data(base64Encoded: try #require(originalBlocks.last?["data"] as? String)) == firstData)
        #expect(acp.notifications.isEmpty)

        let steerings = acp.requests.filter { $0.method == "_session/steering" }
        #expect(steerings.count == 1)
        #expect(steerings[0].params["sessionId"] as? String == sessionID)
        let blocks = try #require(steerings[0].params["prompt"] as? [[String: Any]])
        #expect(blocks.count == 2)
        #expect(blocks[0]["type"] as? String == "text" && blocks[0]["text"] as? String == "こちらも確認して")
        #expect(blocks[1]["type"] as? String == "image" && blocks[1]["mimeType"] as? String == "image/png")
        #expect(Data(base64Encoded: try #require(blocks[1]["data"] as? String)) == secondData)
        #expect(outputs.contains {
            guard case .message(let message) = $0 else { return false }
            return message.role == .answer && message.content == .markdown("2枚の画像を確認しました。")
        })
    }

    // CP-F-015：実行前・中断要求中・完了後の追送は拒否され、意図しない新しい依頼が始まらない。
    @Test(.timeLimit(.minutes(1)), arguments: [TurnState.idle, .beforePrompt, .completed, .stopping])
    func rejectsAdditionalInputWithoutSending(state: TurnState) async throws {
        let sessionID = "copilot-steering-reject"
        let acp = CopilotTestACP()
        let adapter: CopilotAdapter
        switch state {
        case .idle:
            adapter = acp.makeAdapter { method, _ in
                guard method == "initialize" else { throw AgentError(.unsupported, "想定外のACP要求: \(method)") }
                return .result(["protocolVersion": 1, "_meta": ["steering": ["supported": true]]])
            }
            try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        case .beforePrompt:
            adapter = acp.makeAdapter { method, _ in
                switch method {
                case "initialize": return .result(["protocolVersion": 1, "_meta": ["steering": ["supported": true]]])
                case "session/new": return .hold
                default: throw AgentError(.unsupported, "想定外のACP要求: \(method)")
                }
            }
            try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
            try await adapter.send([.text("最初の依頼")])
        case .completed:
            adapter = try await startHeldTurn(acp: acp, sessionID: sessionID, stage: .beforeResponse)
            try acp.finishPrompt()
            _ = try await collectTurn(adapter)
        case .stopping:
            adapter = try await startHeldTurn(acp: acp, sessionID: sessionID, stage: .beforeResponse)
            try await adapter.interrupt()
        }
        defer { adapter.close() }

        let promptCount = acp.requests.filter { $0.method == "session/prompt" }.count
        // CP-F-015 基準：追送できない状態では .conflict で拒否し、_session/steering も追加の session/prompt も送らない。
        await #expect {
            try await adapter.sendAdditionalInput([.text("追加指示")])
        } throws: { ($0 as? AgentError)?.code == .conflict }
        #expect(!acp.requests.contains { $0.method == "_session/steering" })
        #expect(acp.requests.filter { $0.method == "session/prompt" }.count == promptCount)
    }

    private func startHeldTurn(
        acp: CopilotTestACP,
        sessionID: String,
        stage: Stage,
        initialInput: [AgentInput] = [.text("最初の依頼")]
    ) async throws -> CopilotAdapter {
        let promptReady = AsyncStream<Void>.makeStream()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result([
                    "protocolVersion": 1,
                    "agentCapabilities": ["promptCapabilities": ["image": true]],
                    "_meta": ["steering": ["supported": true]],
                ])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                switch stage {
                case .beforeResponse: break
                case .generating:
                    try receive(CopilotTestACP.textUpdate("生成中の本文", sessionID: sessionID, messageID: "draft"))
                case .runningTool:
                    try receive(CopilotTestACP.sessionUpdate([
                        "sessionUpdate": "tool_call", "toolCallId": "tool-1",
                        "title": "Viewing file", "kind": "read", "status": "in_progress",
                    ], sessionID: sessionID))
                }
                promptReady.continuation.yield(())
                return .holdPrompt
            case "_session/steering":
                return .result(["outcome": "injected"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send(initialInput)
        var iterator = promptReady.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        promptReady.continuation.finish()
        return adapter
    }

    private static func completionUpdates(sessionID: String, stage: Stage) throws -> [Data] {
        var updates: [Data] = []
        if stage == .runningTool {
            updates.append(try CopilotTestACP.sessionUpdate([
                "sessionUpdate": "tool_call_update", "toolCallId": "tool-1", "status": "completed",
            ], sessionID: sessionID))
        }
        updates.append(try CopilotTestACP.sessionEvent("assistant.message", data: [
            "messageId": "final", "content": "追加の制約を反映しました。", "toolRequests": [],
        ], sessionID: sessionID))
        return updates
    }
}

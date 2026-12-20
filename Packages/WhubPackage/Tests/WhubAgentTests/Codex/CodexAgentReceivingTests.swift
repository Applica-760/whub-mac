import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CodexAgentReceivingTests {
    @Test func fragmentedJSONKeepsUnicodeEmptyLinesAndMultipleMessages() throws {
        let messages: [[String: Any]] = [["id": 1, "text": String(repeating: "日本語👩‍💻", count: 2000)], ["id": 2, "text": "second"]]
        var bytes = Data([10])
        for message in messages {
            bytes.append(try JSONSerialization.data(withJSONObject: message))
            bytes.append(contentsOf: [10, 10])
        }
        for size in [1, 127, bytes.count] {
            var buffer = AgentProcess.LineBuffer()
            var received: [[String: Any]] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                try buffer.append(Data(bytes[start..<min(start + size, bytes.count)])) {
                    received.append(try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]))
                }
            }
            #expect(received.count == messages.count)
            for (actual, expected) in zip(received, messages) {
                #expect(actual["id"] as? Int == expected["id"] as? Int)
                #expect(actual["text"] as? String == expected["text"] as? String)
            }
        }
    }

    @Test func unterminatedLineWaitsAndMalformedJSONThrows() throws {
        var buffer = AgentProcess.LineBuffer()
        var received: [Data] = []
        buffer.append(Data("{\"id\":1}".utf8)) { received.append($0) }
        #expect(received.isEmpty)
        buffer.append(Data("\n".utf8)) { received.append($0) }
        #expect(received == [Data("{\"id\":1}".utf8)])
        #expect(throws: (any Error).self) {
            try buffer.append(Data("invalid\n".utf8)) { _ = try JSONSerialization.jsonObject(with: $0) }
        }
    }

    @Test func streamedItemsRetainDeltasUntilFinalTextAndInferOnlyLastAnswer() throws {
        var turn = CodexAgentTurn()
        turn.updateItem(["id": "a", "type": "agentMessage", "phase": "commentary", "text": "progress"], completed: true)
        turn.updateItem(["id": "b", "type": "agentMessage"], completed: false)
        turn.items[1].delta = "stream"
        turn.updateItem(["id": "b", "type": "agentMessage"], completed: true)
        #expect(turn.items[1].delta == "stream")
        turn.inferFinalAnswerIfNeeded()
        #expect(turn.answers.map(\.id) == ["b"])
        turn.updateItem(["id": "b", "type": "agentMessage", "phase": "final_answer", "text": "final"], completed: true)
        #expect(turn.items[1].delta.isEmpty && turn.items[1].text == "final")
        turn.updateItem(["id": "reason", "type": "reasoning"], completed: true)
        #expect(turn.items.count == 2)
    }

    // CDX-F-001：同じ会話で次のターンを中断すると、実行中のターンを指定して中断要求を送る。
    @Test func interruptTargetsTheCurrentTurn() async throws {
        var turnID = "turn-1"
        var interrupts: [[String: Any]] = []
        let session = CodexAdapter(request: { method, params, _ in
            switch method {
            case "thread/start": return ["thread": ["id": "thread-1"]]
            case "turn/start": return ["turn": ["id": turnID]]
            case "turn/interrupt":
                interrupts.append(params)
                return [:]
            default: throw CodexAgentError(message: method)
            }
        })
        defer { session.close() }
        try await session.connect(directory: FileManager.default.currentDirectoryPath)
        try await session.send([.text("first")])
        session.receive("turn/completed", params: [
            "threadId": "thread-1", "turn": ["id": "turn-1", "status": "completed"]
        ], requestID: nil)
        turnID = "turn-2"
        try await session.send([.text("second")])
        try await session.interrupt()

        // CDX-F-001 基準：turn/interrupt は同じ会話の2ターン目だけを対象にする。
        #expect(interrupts.map { $0["threadId"] as? String } == ["thread-1"])
        #expect(interrupts.map { $0["turnId"] as? String } == ["turn-2"])
    }

    @Test func liveSessionSteersImagesAndSkillsWithoutStartingAnotherTurn() async throws {
        var calls: [String] = []
        var steer: [String: Any] = [:]
        let session = CodexAdapter(request: { method, params, _ in
            calls.append(method)
            switch method {
            case "thread/start": return ["thread": ["id": "thread-1"]]
            case "turn/start": return ["turn": ["id": "turn-1"]]
            case "turn/steer": steer = params; return ["turnId": "turn-1"]
            case "skills/list": return ["data": [["skills": [["name": "review", "path": "/skills/review"]]]]]
            default: throw CodexAgentError(message: method)
            }
        })
        defer { session.close() }
        try await session.connect(directory: FileManager.default.currentDirectoryPath)
        let skill = try #require(try await session.loadSkills().first)
        try await session.send([.text("first")])
        let image = try AgentImageAttachment(data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), mediaType: "image/png")
        try await session.sendAdditionalInput([.text("more"), .image(image), .skill(skill)])
        #expect(calls.filter { $0 == "turn/start" }.count == 1)
        #expect(steer["expectedTurnId"] as? String == "turn-1")
        let inputs = try #require(steer["input"] as? [[String: Any]])
        #expect(inputs.map { $0["type"] as? String } == ["text", "image", "skill"])
        #expect((inputs[1]["url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
        #expect(inputs[2]["path"] as? String == "/skills/review")
    }

    // CDX-F-002：初回送信前とターン完了後は、追送を拒否して turn/steer を送らない。
    @Test(arguments: [false, true])
    func rejectsAdditionalInputWithoutActiveTurn(afterCompletion: Bool) async throws {
        var calls: [String] = []
        let session = CodexAdapter(request: { method, _, _ in
            calls.append(method)
            switch method {
            case "thread/start": return ["thread": ["id": "thread-1"]]
            case "turn/start": return ["turn": ["id": "turn-1"]]
            case "turn/steer": return ["turnId": "turn-1"]
            default: throw CodexAgentError(message: method)
            }
        })
        defer { session.close() }
        try await session.connect(directory: FileManager.default.currentDirectoryPath)
        if afterCompletion {
            try await session.send([.text("first")])
            session.receive("turn/completed", params: [
                "threadId": "thread-1", "turn": ["id": "turn-1", "status": "completed"]
            ], requestID: nil)
        }

        // CDX-F-002 基準：有効な入力でもエラーになり、turn/steer の送信は0件。
        await #expect(throws: CodexAgentError.self) { try await session.sendAdditionalInput([.text("more")]) }
        #expect(!calls.contains("turn/steer"))
    }

    @Test(.timeLimit(.minutes(1)))
    func foreignThreadEventsAreIgnored() async throws {
        let session = CodexAdapter(request: { method, _, _ in
            method == "thread/start" ? ["thread": ["id": "thread-1"]] : ["turn": ["id": "turn-1"]]
        })
        defer { session.close() }
        try await session.connect(directory: FileManager.default.currentDirectoryPath)
        try await session.send([.text("first")])
        session.receive("item/completed", params: ["threadId": "other", "item": ["id": "wrong", "type": "agentMessage", "text": "wrong"]], requestID: nil)
        session.receive("item/completed", params: ["threadId": "thread-1", "turnId": "turn-1", "item": ["id": "answer", "type": "agentMessage", "text": "answer"]], requestID: nil)
        session.receive("turn/completed", params: ["threadId": "thread-1", "turn": ["id": "turn-1", "status": "completed"]], requestID: nil)
        var outputs: [String: AgentOutput] = [:]
        for await event in session.events {
            if case .output(let output) = event { outputs[output.id] = output }
            if case .completed = event { break }
        }
        #expect(Array(outputs.keys) == ["answer"])
        let answers = outputs.values.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output, message.role == .answer else { return nil }
            return message
        }
        #expect(answers.count == 1)
    }
}

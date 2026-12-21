import Foundation
import Testing
@testable import WhubAgent

extension CopilotAdapterTests {
    // CP-F-008：添付画像が本文と同じ依頼に含まれ、Copilotが参照できる。
    @Test(.timeLimit(.minutes(1)))
    func sendsAttachedImageInACPPrompt() async throws {
        let sessionID = "copilot-image-session"
        let imageData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let image = try AgentImageAttachment(data: imageData, mediaType: "image/png")
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1, "agentCapabilities": ["promptCapabilities": ["image": true]]])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                try receive(CopilotTestACP.textUpdate("画像を確認しました。", sessionID: sessionID))
                return .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("添付画像を確認して"), .image(image)])
        let outputs = try await collectTurn(adapter)

        // CP-F-008 基準：1回のsession/promptに本文と元の画像データ・メディア種別が含まれ、回答が返る。
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.count == 1)
        #expect(prompts[0].params["sessionId"] as? String == sessionID)
        let blocks = try #require(prompts[0].params["prompt"] as? [[String: Any]])
        #expect(blocks.count == 2)
        #expect(blocks[0]["type"] as? String == "text" && blocks[0]["text"] as? String == "添付画像を確認して")
        #expect(blocks[1]["type"] as? String == "image" && blocks[1]["mimeType"] as? String == "image/png")
        let encoded = try #require(blocks[1]["data"] as? String)
        #expect(Data(base64Encoded: encoded) == imageData)
        #expect(outputs.contains {
            guard case .message(let message) = $0 else { return false }
            return message.role == .answer && message.content == .markdown("画像を確認しました。")
        })
    }

    // CP-F-009：その会話で利用できるスキルを一覧から選べる。
    @Test(.timeLimit(.minutes(1)))
    func listsSkillsAvailableInSession() async throws {
        let sessionID = "copilot-skill-session"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                try receive(CopilotTestACP.sessionUpdate([
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [
                        ["name": "skill-beta", "description": "Betaの説明"],
                        ["name": "skill-alpha", "description": "Alphaの説明"],
                        ["name": "skill-alpha", "description": "重複は無視される"],
                    ],
                ], sessionID: sessionID))
                return .result(["sessionId": sessionID])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let initial = try await adapter.loadSkills()
        try acp.deliver([
            "jsonrpc": "2.0", "method": "session/update",
            "params": [
                "sessionId": "other-session",
                "update": [
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [["name": "foreign-skill", "description": "別セッション"]],
                ],
            ],
        ])
        let skills = try await adapter.loadSkills()

        // CP-F-009 基準：現在セッションのスキルだけを重複なく昇順で返し、別セッションの通知や不要な通信を混ぜない。
        let expected = [
            AgentSkill(id: "skill-alpha", name: "skill-alpha", description: "Alphaの説明"),
            AgentSkill(id: "skill-beta", name: "skill-beta", description: "Betaの説明"),
        ]
        #expect(initial == expected && skills == expected)
        #expect(acp.requests.map(\.method) == ["initialize", "session/new"])
        adapter.close()
        for await event in adapter.events {
            Issue.record("スキル取得で想定外のイベントを受信した: \(event)")
        }
    }

    // CP-F-010：選んだスキルを指定して本文を送信でき、スキル名が二重に付かない。
    @Test(.timeLimit(.minutes(1)))
    func sendsSelectedSkillOnce() async throws {
        let sessionID = "copilot-skill-send-session"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                try receive(CopilotTestACP.sessionUpdate([
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [["name": "plan", "description": "計画"]],
                ], sessionID: sessionID))
                return .result(["sessionId": sessionID])
            case "session/prompt":
                return .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let plan = try #require(try await adapter.loadSkills().first { $0.name == "plan" })
        try await adapter.send([.text("$plan 実装方針を整理して"), .skill(plan)])
        _ = try await collectTurn(adapter)
        try await adapter.send([.text("確認して"), .skill(plan)])
        _ = try await collectTurn(adapter)

        // CP-F-010 基準：本文の $name を除き /name 形式で1回だけ指定され、本文のみの指定でも /name 形式で送られる。
        let sent = acp.requests.filter { $0.method == "session/prompt" }
            .compactMap { $0.params["prompt"] as? [[String: String]] }
        #expect(sent == [
            [["type": "text", "text": "/plan 実装方針を整理して"]],
            [["type": "text", "text": "/plan 確認して"]],
        ])
    }

    // CP-F-011：利用できないスキルや非対応の画像を指定すると、本文だけを送らずに理由を示す。
    @Test(.timeLimit(.minutes(1)))
    func rejectsUnavailableInputWithoutSending() async throws {
        let sessionID = "copilot-invalid-input"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1, "agentCapabilities": ["promptCapabilities": ["image": false]]])
            case "session/new":
                try receive(CopilotTestACP.sessionUpdate([
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [["name": "plan", "description": "計画"], ["name": "goal", "description": "目標"]],
                ], sessionID: sessionID))
                return .result(["sessionId": sessionID])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let skills = try await adapter.loadSkills()
        let plan = try #require(skills.first { $0.name == "plan" })
        let goal = try #require(skills.first { $0.name == "goal" })
        let unknown = AgentSkill(id: "unknown", name: "unknown", description: "")
        let image = try AgentImageAttachment(data: Data([0x89, 0x50, 0x4E, 0x47]), mediaType: "image/png")

        // CP-F-011 基準：未取得スキル・複数スキル・画像非対応時の画像添付はいずれも拒否し、session/prompt を送らない。
        for invalid: [AgentInput] in [[.text("実行"), .skill(unknown)], [.skill(plan), .skill(goal)]] {
            await #expect { try await adapter.send(invalid) } throws: { ($0 as? AgentError)?.code == .invalidInput }
        }
        await #expect {
            try await adapter.send([.text("画像を見て"), .image(image)])
        } throws: {
            guard let error = $0 as? AgentError else { return false }
            return error.code == .unsupported && error.message.contains("画像")
        }
        #expect(!acp.requests.contains { $0.method == "session/prompt" })
    }
}

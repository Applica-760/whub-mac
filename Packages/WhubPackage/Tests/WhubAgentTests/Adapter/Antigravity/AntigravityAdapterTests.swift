import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AntigravityAdapterTests {
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func acceptsWorkspaceEditsBeforeFirstPrompt(resuming: Bool) async throws {
        let sessionID = "edit-session"
        let directory = FileManager.default.currentDirectoryPath
        var mode = "default"
        let adapter = AntigravityAdapter(request: { method, params, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new", "session/load":
                #expect(method == (resuming ? "session/load" : "session/new"))
                return ["sessionId": sessionID, "configOptions": [[
                    "id": "mode", "category": "mode", "type": "select", "currentValue": mode,
                    "options": [["value": "default"], ["value": "accept-edits"]],
                ]]]
            case "session/set_config_option":
                #expect(params["sessionId"] as? String == sessionID)
                #expect(params["configId"] as? String == "mode")
                mode = try #require(params["value"] as? String)
                return ["configOptions": [["id": "mode", "currentValue": mode]]]
            case "session/prompt":
                #expect(mode == "accept-edits")
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: directory)
        if resuming {
            _ = try await adapter.resume(AgentHistoryEntry(id: sessionID, name: nil, preview: nil,
                                                           directory: directory, updatedAt: Date()))
        }
        try await adapter.send([.text("設定ファイルを更新して")])
        for await event in adapter.events {
            if case .completed = event { return }
            if case .failed(let message) = event { throw AgentError(.adapterFailed, message) }
        }
        Issue.record("ターンの完了前にAntigravityのイベント受信が終了した")
    }

    // AG-F-001：送信した回答の本文がターン完了前から届き、完了時に1件のMarkdown回答にまとまる。
    @Test(.timeLimit(.minutes(1)))
    func convertsACPChunksIntoOneCompletedMarkdownAnswer() async throws {
        let updates: [(sessionID: String, update: [String: Any])] = [
            ("session-1", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "# 見出し\n"]]),
            // 別セッションの通知が混ざっても回答に混入しないことも確認する。
            ("other-session", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "混入しない本文"]]),
            ("session-1", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "本文"]]),
        ]
        let outputs = try await replay(updates)
        let answerUpdates = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output, message.role == .answer else { return nil }
            return message
        }

        let first = try #require(answerUpdates.first)
        #expect(first.status == .running)
        #expect(first.content == .markdown("# 見出し\n"))
        #expect(answerUpdates.contains { $0.status == .running && $0.content == .markdown("# 見出し\n本文") })

        let last = try #require(answerUpdates.last)
        #expect(Set(answerUpdates.map(\.id)) == [first.id])
        #expect(last.status == .completed)
        #expect(last.content == .markdown("# 見出し\n本文"))
    }

    // AG-F-002：ツール呼び出しが出力に現れ、実行が終わると同じ呼び出しが完了状態になる。
    @Test(.timeLimit(.minutes(1)))
    func convertsACPToolCallIntoOneCompletedToolUse() async throws {
        let outputs = try await replay([
            ("session-1", ["sessionUpdate": "tool_call", "toolCallId": "read-config",
                           "title": "設定ファイルを読む", "kind": "read", "status": "pending"]),
            ("session-1", ["sessionUpdate": "tool_call_update", "toolCallId": "read-config", "status": "unknown_status"]),
            ("session-1", ["sessionUpdate": "tool_call_update", "toolCallId": "read-config", "status": "completed"]),
            ("session-1", ["sessionUpdate": "tool_call", "toolCallId": "run-check",
                           "title": "検証を実行", "kind": "execute", "status": "in_progress"]),
            ("session-1", ["sessionUpdate": "tool_call_update", "toolCallId": "run-check", "status": "failed"]),
        ])
        let toolUpdates = outputs.compactMap { output -> AgentToolUse? in
            guard case .toolUse(let toolUse) = output else { return nil }
            return toolUse
        }
        let readUpdates = toolUpdates.filter { $0.id == "read-config" }
        let checkUpdates = toolUpdates.filter { $0.id == "run-check" }

        #expect(readUpdates.map(\.status) == [.running, .running, .completed])
        #expect(Set(readUpdates.map(\.tool.name)) == ["設定ファイルを読む"])
        #expect(checkUpdates.map(\.status) == [.running, .failed])
        #expect(Set(checkUpdates.map(\.tool.name)) == ["検証を実行"])
    }

    // AG-F-003：実行中のターンを中断すると、ターンが中断状態で終わる。
    @Test(.timeLimit(.minutes(1)))
    func interruptsRunningACPTurn() async throws {
        let sessionID = "interrupt-session"
        let cancellation = AsyncStream<Void>.makeStream()
        var written: [[String: Any]] = []
        let client = AntigravityClient(request: { method, _, receive in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                try receive(try Self.updateLine(sessionID: sessionID, update: [
                    "sessionUpdate": "agent_message_chunk",
                    "content": ["type": "text", "text": "途中の回答"],
                ]))
                var signals = cancellation.stream.makeAsyncIterator()
                guard await signals.next() != nil else { throw CancellationError() }
                return ["stopReason": "cancelled"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        }, write: { message in
            written.append(message)
            if message["method"] as? String == "session/cancel" {
                cancellation.continuation.yield(())
            }
        })
        let adapter = AntigravityAdapter(client: client)

        let timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            cancellation.continuation.finish()
            adapter.close()
        }
        defer {
            timeout.cancel()
            cancellation.continuation.finish()
            adapter.close()
        }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("test")])

        var runningAnswer: AgentMessage?
        var interruptedAnswer: AgentMessage?
        for await event in adapter.events {
            switch event {
            case .output(.message(let answer)) where answer.status == .running && runningAnswer == nil:
                runningAnswer = answer
                #expect(answer.content == .markdown("途中の回答"))
                try await adapter.interrupt()
            case .output(.message(let answer)) where answer.status == .interrupted:
                interruptedAnswer = answer
            case .interrupted:
                let cancel = try #require(written.first)
                #expect(written.count == 1)
                #expect(cancel["jsonrpc"] as? String == "2.0")
                #expect(cancel["id"] == nil)
                #expect(cancel["method"] as? String == "session/cancel")
                #expect((cancel["params"] as? [String: Any])?["sessionId"] as? String == sessionID)

                let before = try #require(runningAnswer)
                let after = try #require(interruptedAnswer)
                #expect(after.id == before.id)
                #expect(after.content == before.content)
                return
            case .completed:
                Issue.record("中断を指示したターンが正常完了した")
                return
            case .failed(let message):
                Issue.record("中断を指示したターンが失敗した。\(message)")
                return
            default:
                break
            }
        }
        Issue.record("ターンの中断を受信する前に接続が終了した")
    }

    // AG-F-003 境界条件：session/prompt 送信前に中断された場合は、プロンプトもキャンセルも送らず即中断する。
    @Test(.timeLimit(.minutes(1)))
    func interruptsTurnBeforePromptStartsWithoutSendingRPC() async throws {
        var sentPrompt = false
        var written: [[String: Any]] = []
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": "pre-interrupt-session"]
            case "session/prompt":
                sentPrompt = true
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        }, write: { message in
            written.append(message)
        })
        let adapter = AntigravityAdapter(client: client)
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("test")])
        try await adapter.interrupt()

        for await event in adapter.events {
            switch event {
            case .interrupted:
                #expect(!sentPrompt)
                #expect(written.isEmpty)
                return
            case .completed:
                Issue.record("送信前に中断したターンが正常完了した")
                return
            case .failed(let message):
                Issue.record("送信前に中断したターンが失敗した。\(message)")
                return
            default:
                break
            }
        }
        Issue.record("ターンの中断を受信する前に接続が終了した")
    }

    // AG-F-004：添付画像をコンテキストとして送信すると、ACPの画像ブロックとしてプロンプトに付与される。
    @Test(.timeLimit(.minutes(1)))
    func sendsAttachedImageInACPPrompt() async throws {
        let sessionID = "image-session"
        let imageData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let image = try AgentImageAttachment(data: imageData, mediaType: "image/png")
        var sentPrompt: [[String: Any]]?
        let adapter = AntigravityAdapter(request: { method, params, receive in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                try #require(params["sessionId"] as? String == sessionID)
                sentPrompt = params["prompt"] as? [[String: Any]]
                try receive(try Self.updateLine(sessionID: sessionID, update: [
                    "sessionUpdate": "agent_message_chunk",
                    "content": ["type": "text", "text": "受け取りました"],
                ]))
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("添付画像を確認して"), .image(image)])

        var completedAnswer: AgentMessage?
        for await event in adapter.events {
            switch event {
            case .output(.message(let answer)) where answer.role == .answer && answer.status == .completed:
                completedAnswer = answer
            case .completed:
                let prompt = try #require(sentPrompt)
                #expect(prompt.count == 2)
                #expect(prompt[0]["type"] as? String == "text")
                #expect(prompt[0]["text"] as? String == "添付画像を確認して")
                #expect(prompt[1]["type"] as? String == "image")
                #expect(prompt[1]["mimeType"] as? String == "image/png")
                let encoded = try #require(prompt[1]["data"] as? String)
                #expect(Data(base64Encoded: encoded) == imageData)

                let answer = try #require(completedAnswer)
                #expect(answer.content == .markdown("受け取りました"))
                return
            case .failed(let message):
                Issue.record("画像付き送信のターンが失敗した。\(message)")
                return
            case .interrupted:
                Issue.record("画像付き送信のターンが中断された")
                return
            default:
                break
            }
        }
        Issue.record("画像付き送信の完了を受信する前に接続が終了した")
    }

    // AG-F-013：`agy` が通知したスキルを選択肢として取得できる。
    @Test(.timeLimit(.minutes(1)))
    func loadsSkillsNotifiedByAvailableCommandsUpdate() async throws {
        let sessionID = "skill-session"
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/new": return ["sessionId": sessionID]
            default: throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        let adapter = AntigravityAdapter(client: client)
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        #expect(try await adapter.loadSkills().isEmpty)

        try client.receive(try Self.updateLine(sessionID: sessionID, update: [
            "sessionUpdate": "available_commands_update",
            "availableCommands": [
                ["name": "skill-beta", "description": "Betaの説明"],
                ["name": "skill-alpha", "description": "Alphaの説明"],
                ["name": "skill-alpha", "description": "重複は無視される"],
            ],
        ]))
        try client.receive(try Self.updateLine(sessionID: "other-session", update: [
            "sessionUpdate": "available_commands_update",
            "availableCommands": [["name": "foreign-skill", "description": "別セッション"]],
        ]))

        let skills = try await adapter.loadSkills()
        #expect(skills == [
            AgentSkill(id: "skill-alpha", name: "skill-alpha", description: "Alphaの説明"),
            AgentSkill(id: "skill-beta", name: "skill-beta", description: "Betaの説明"),
        ])

        adapter.close()
        for await event in adapter.events {
            Issue.record("スキル取得で想定外のイベントを受信した: \(event)")
        }
    }

    // AG-F-013 境界条件：接続直後の並行取得で session/new を1回にまとめ、直後に届く通知を待ってスキルを返す。
    @Test(.timeLimit(.minutes(1)))
    func coalescesSessionCreationAndWaitsForPostNewSkillsNotification() async throws {
        let sessionID = "concurrent-skill-session"
        var sessionNewCount = 0
        @MainActor final class Ref { var client: AntigravityClient? }
        let ref = Ref()
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                sessionNewCount += 1
                try await Task.sleep(for: .milliseconds(20))
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(20))
                    try? ref.client?.receive(try Self.updateLine(sessionID: sessionID, update: [
                        "sessionUpdate": "available_commands_update",
                        "availableCommands": [["name": "delayed-skill", "description": "遅延通知"]],
                    ]))
                }
                return [
                    "sessionId": sessionID,
                    "configOptions": [[
                        "id": "model", "category": "model", "type": "select",
                        "currentValue": "model-alpha",
                        "options": [["value": "model-alpha", "name": "Model Alpha"]],
                    ]],
                ]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        ref.client = client
        let adapter = AntigravityAdapter(client: client)
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        async let modelsTask = adapter.loadModelOptions()
        async let skillsTask = adapter.loadSkills()
        let (models, skills) = try await (modelsTask, skillsTask)

        #expect(sessionNewCount == 1)
        #expect(models.map(\.modelID) == ["model-alpha"])
        #expect(skills == [AgentSkill(id: "delayed-skill", name: "delayed-skill", description: "遅延通知")])
    }

    // AG-F-021：取得済みのスキルは指定順に /name 形式で送り、未取得のスキルは .invalidInput で拒否する。
    @Test(.timeLimit(.minutes(1)))
    func sendsSelectedSkillsAsSlashCommandsAndRejectsUnknownSkill() async throws {
        var sentPrompts: [[[String: Any]]] = []
        let adapter = AntigravityAdapter(request: { method, params, receive in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/new":
                try receive(try Self.updateLine(sessionID: "s1", update: [
                    "sessionUpdate": "available_commands_update",
                    "availableCommands": [["name": "plan", "description": "計画"], ["name": "goal", "description": "目標"]],
                ]))
                return ["sessionId": "s1"]
            case "session/prompt":
                sentPrompts.append(try #require(params["prompt"] as? [[String: Any]]))
                return ["stopReason": "end_turn"]
            default: throw AgentError(.unsupported, method)
            }
        })
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let skills = try await adapter.loadSkills()
        let plan = try #require(skills.first { $0.name == "plan" })
        let goal = try #require(skills.first { $0.name == "goal" })

        try await adapter.send([.text("$plan 実装方針を整理して"), .skill(plan)])
        for await event in adapter.events { if case .completed = event { break } }

        // AG-F-021 基準：本文の $name を除き /name 形式のテキストとして session/prompt に送られる。
        #expect(sentPrompts.count == 1 && sentPrompts[0].count == 1)
        #expect(sentPrompts[0][0]["type"] as? String == "text" && sentPrompts[0][0]["text"] as? String == "/plan 実装方針を整理して")

        try await adapter.send([.text("$goal 実装方針を整理して $plan"), .skill(plan), .skill(goal)])
        for await event in adapter.events { if case .completed = event { break } }

        // AG-F-021 基準：複数のスキルは指定順に並び、対応する $name は本文から除かれる。
        try #require(sentPrompts.count == 2 && sentPrompts[1].count == 1)
        #expect(sentPrompts[1][0]["text"] as? String == "/plan /goal 実装方針を整理して")

        // AG-F-021 基準：未取得スキルを含むと .invalidInput で拒否し、session/prompt を送らない。
        let unknown = AgentSkill(id: "unknown", name: "unknown", description: "")
        await #expect { try await adapter.send([.skill(plan), .skill(unknown)]) } throws: {
            ($0 as? AgentError)?.code == .invalidInput
        }
        #expect(sentPrompts.count == 2)
    }

    private func replay(_ updates: [(sessionID: String, update: [String: Any])]) async throws -> [AgentOutput] {
        let sessionID = "session-1"
        let adapter = AntigravityAdapter(request: { method, _, receive in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                for entry in updates {
                    try receive(try Self.updateLine(sessionID: entry.sessionID, update: entry.update))
                }
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("test")])

        var outputs: [AgentOutput] = []
        for await event in adapter.events {
            switch event {
            case .output(let output):
                outputs.append(output)
            case .completed:
                return outputs
            case .failed(let message):
                throw AgentError(.adapterFailed, "Antigravityのターンが失敗した。\(message)")
            case .interrupted:
                throw AgentError(.adapterFailed, "Antigravityのターンが中断された。")
            default:
                break
            }
        }
        try Task.checkCancellation()
        throw AgentError(.adapterFailed, "ターンの完了前にAntigravityのイベント受信が終了した。")
    }

    private static func updateLine(sessionID: String, update: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": ["sessionId": sessionID, "update": update],
        ])
    }
}

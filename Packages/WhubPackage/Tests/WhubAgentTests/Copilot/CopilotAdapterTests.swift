import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotAdapterTests {
    // CP-F-002：接続できないとき、CLIが見つからない場合とサインインが必要な場合を区別できる。
    @Test(.timeLimit(.minutes(1)))
    func distinguishesMissingCLIFromSignInRequired() async throws {
        let directory = FileManager.default.currentDirectoryPath
        let missingCLI = CopilotTestACP()
        let unavailable = missingCLI.makeAdapter(startError: AgentError(.adapterFailed, "Copilot CLIが見つかりません。")) { method, _ in
            throw AgentError(.unsupported, "想定外のACP要求: \(method)")
        }
        defer { unavailable.close() }

        // CP-F-002 基準：CLIがなければ接続時にその理由が分かり、ACP通信は始まらない。
        await #expect { try await unavailable.connect(directory: directory) } throws: {
            guard let error = $0 as? AgentError else { return false }
            return error.message.contains("CLIが見つかりません")
        }
        #expect(missingCLI.requests.isEmpty)

        let signedOut = CopilotTestACP()
        let needsSignIn = signedOut.makeAdapter { method, _ in
            switch method {
            case "initialize":
                .result(["protocolVersion": 1, "authMethods": [[
                    "id": "copilot-login", "name": "Log in with Copilot CLI", "description": "Run `copilot login` in the terminal",
                ]]])
            case "session/new":
                .error(code: -32000, message: "Authentication required")
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { needsSignIn.close() }

        // CP-F-002 基準：セッション開始に認証が必要なら copilot login が案内され、本文は送信されない。
        await #expect {
            try await needsSignIn.connect(directory: directory)
            try await needsSignIn.send([.text("こんにちは")])
            _ = try await collectTurn(needsSignIn)
        } throws: {
            guard let error = $0 as? AgentError else { return false }
            return error.message.contains("copilot login") && !error.message.contains("CLIが見つかりません")
        }
        #expect(signedOut.requests.map(\.method) == ["initialize", "session/new"])
    }

    // CP-F-005：実行中にCLIとの接続が切れると、失敗したことが分かり、実行中や承認待ちの状態が残らない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func failsRunningTurnAndClearsPendingRequestsOnDisconnect() async throws {
        // 承認待ちで接続が切れたとき、切断理由を伴ってターンが失敗し、未解決の要求が残らないことを確認する。
    }

    // CP-F-006：ローカルの会話を閉じると接続が終了し、遅れて届いた応答が別の会話に混ざらない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func closesConnectionAndIgnoresLateEvents() async throws {
        // 明示的に閉じた会話のイベント購読が終了し、遅延した応答が別の会話に届かないことを確認する。
    }

    // CP-F-007：送信した本文が依頼として記録され、対応する回答を受け取れる。
    @Test(.timeLimit(.minutes(1)))
    func sendsTextAndReceivesAnswer() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
        let sessionID = "copilot-text-session"
        let input = "設定について教えて"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                try receive(CopilotTestACP.textUpdate("# 設定\n", sessionID: sessionID))
                try receive(CopilotTestACP.textUpdate("設定を確認しました。", sessionID: sessionID))
                return .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: directory)
        try await adapter.send([.text(input)])
        let outputs = try await collectTurn(adapter)

        // CP-F-007 基準：指定したディレクトリで会話を始め、その会話へ指定の本文を1回送る。
        let starts = acp.requests.filter { $0.method == "session/new" }
        #expect(starts.count == 1)
        #expect(starts.first?.params["cwd"] as? String == directory)
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.count == 1)
        #expect(prompts.first?.params["sessionId"] as? String == sessionID)
        #expect(prompts.first?.params["prompt"] as? [[String: String]] == [["type": "text", "text": input]])

        // CP-F-007 基準：送った依頼に対応する回答をMarkdownで受け取り、ターンが完了する。
        let answers = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output, message.role == .answer, message.status == .completed else { return nil }
            return message
        }
        #expect(answers.map(\.content) == [.markdown("# 設定\n設定を確認しました。")])
    }

    // CP-F-003：回答後の追質問を同じACPセッションに送る。
    @Test(.timeLimit(.minutes(1)))
    func reusesACPSessionForFollowUp() async throws {
        let acp = CopilotTestACP()
        let sessionID = "copilot-follow-up-session"
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize": .result(["protocolVersion": 1])
            case "session/new": .result(["sessionId": sessionID])
            case "session/prompt": .result(["stopReason": "end_turn"])
            default: throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let first = "最初の質問"
        let second = "続きの質問"
        try await adapter.send([.text(first)])
        _ = try await collectTurn(adapter)
        try await adapter.send([.text(second)])
        _ = try await collectTurn(adapter)

        // CP-F-003 基準：会話を作るのは1回だけで、最初の質問と続きが同じセッションに送信順で届く。
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.compactMap { $0.params["sessionId"] as? String } == [sessionID, sessionID])
        let sent = prompts.compactMap { $0.params["prompt"] as? [[String: String]] }
        #expect(sent == [[["type": "text", "text": first]], [["type": "text", "text": second]]])
    }

    // CP-F-016：途中の応答は作業履歴の「進捗メッセージ」にだけ残り、回答本文には一時的にも表示されない。
    @Test(.timeLimit(.minutes(1)))
    func keepsProgressMessagesOutOfAnswer() async throws {
        let adapter = workDisplayAdapter(CopilotTestACP())
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("2つのファイルを確認して")])
        let outputs = try await collectTurn(adapter)

        let messages = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output else { return nil }
            return message
        }
        let progress = messages.filter { $0.role == .progress && $0.title == "進捗メッセージ" }
        let answers = messages.filter { $0.role == .answer }
        try #require(!answers.isEmpty)
        for text in ["最初のファイルを確認します。", "次のファイルも確認します。"] {
            // CP-F-016 基準：各途中文は進捗メッセージに残り、回答として通知された本文には一度も含まれない。
            #expect(progress.contains { contains(text, in: $0.content) })
            #expect(!answers.contains { contains(text, in: $0.content) })
        }
    }

    // CP-F-017：最終回答が確定した時点で、途中の応答を含まない回答が1件のMarkdownとして届く。
    @Test(.timeLimit(.minutes(1)))
    func publishesOnlyFinalMarkdownAnswer() async throws {
        let acp = CopilotTestACP()
        let adapter = workDisplayAdapter(acp, holdReply: true)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            adapter.close()
        }
        defer {
            timeout.cancel()
            adapter.close()
        }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("2つのファイルを確認して")])

        var answers: [AgentContent] = []
        for await event in adapter.events {
            switch event {
            case .output(.message(let message)) where message.role == .answer:
                answers.append(message.content)
                if answers.count == 1 {
                    // CP-F-017 基準：end_turn 前に、最終文の断片だけをつないだMarkdownが届く。
                    #expect(message.content == .markdown("# 確認結果\n2つのファイルを確認しました。"))
                    try acp.finishPrompt()
                }
            case .completed:
                // CP-F-017 基準：断片の途中や、end_turn の受信時に、別の回答が追加されない。
                #expect(answers == [.markdown("# 確認結果\n2つのファイルを確認しました。")])
                let initialize = acp.requests.first { $0.method == "initialize" }
                let capabilities = initialize?.params["clientCapabilities"] as? [String: Any]
                let metadata = capabilities?["_meta"] as? [String: Any]
                let copilot = metadata?["github.com/copilot"] as? [String: Any]
                #expect((copilot?["events"] as? [String])?.contains("assistant.message") == true)
                return
            case .failed(let reason):
                throw AgentError(.adapterFailed, reason)
            default:
                break
            }
        }
        Issue.record("assistant.message の確定後、end_turn を返す前に最終回答が届かなかった")
    }

    // CP-F-018：作業履歴でツールの実行内容を確認でき、同じ項目に成功・失敗と結果が反映される。
    @Test(.timeLimit(.minutes(1)))
    func convertsACPToolCallIntoOneCompletedToolUse() async throws {
        let adapter = workDisplayAdapter(CopilotTestACP())
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("2つのファイルを確認して")])
        let outputs = try await collectTurn(adapter)
        let updates = outputs.compactMap { output -> AgentToolUse? in
            guard case .toolUse(let use) = output else { return nil }
            return use
        }
        let tools = Dictionary(grouping: updates, by: \.id)
        let expected: [(name: String, status: AgentExecutionStatus, result: String)] = [
            ("Viewing sample.txt", .completed, "確認用の本文"),
            ("Viewing missing.txt", .failed, "Path does not exist"),
        ]

        // CP-F-018 基準：各ツールは1項目で、操作名を保ったまま実行中から成否と結果が反映される。
        #expect(tools.count == expected.count)
        for item in expected {
            let history = try #require(tools.values.first { $0.first?.tool.name == item.name })
            #expect(history.first?.status == .running)
            let last = try #require(history.last)
            #expect(last.tool.name == item.name)
            #expect(last.status == item.status)
            #expect(last.result?.contains { contains(item.result, in: $0) } == true)
        }
    }

    // CP-F-019：並列実行したツールの結果が逆順に届いても、それぞれの操作に正しい結果が反映される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func matchesParallelToolResultsByID() async throws {
        // 呼び出し順と結果の到着順を逆にしても、結果が対応するツールIDにだけ反映されることを確認する。
    }

    // CP-F-020：ファイル変更・検索・計画・コンテキスト圧縮の通知を回答本文に混ぜず、作業履歴で区別できる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func distinguishesOperationKindsInWorkHistory() async throws {
        // 操作の種類が作業履歴で判別でき、操作内容が回答として出力されないことを確認する。
    }

    private func workDisplayAdapter(_ acp: CopilotTestACP, holdReply: Bool = false) -> CopilotAdapter {
        let sessionID = "copilot-work-display"
        return acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                try Self.sendWorkUpdates(to: receive, sessionID: sessionID)
                return holdReply ? .holdPrompt : .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
    }

    private static func sendWorkUpdates(to receive: CopilotAdapter.Incoming, sessionID: String) throws {
        let calls: [(file: String, progress: String, status: String, result: [String: String])] = [
            ("sample.txt", "最初のファイルを確認します。", "completed", ["content": "確認用の本文"]),
            ("missing.txt", "次のファイルも確認します。", "failed", ["message": "Path does not exist", "code": "failure"]),
        ]
        for (index, call) in calls.enumerated() {
            let messageID = "progress-\(index)"
            let toolID = "read-\(index)"
            let path = "/workspace/\(call.file)"
            try receive(CopilotTestACP.textUpdate(call.progress, sessionID: sessionID, messageID: messageID))
            try receive(CopilotTestACP.sessionEvent("assistant.message", data: [
                "messageId": messageID, "content": call.progress,
                "toolRequests": [["toolCallId": toolID, "name": "view", "arguments": ["path": path], "type": "function"]],
            ], sessionID: sessionID))
            try receive(CopilotTestACP.sessionUpdate([
                "sessionUpdate": "tool_call", "toolCallId": toolID, "title": "Viewing \(call.file)",
                "kind": "read", "status": "pending", "rawInput": ["path": path],
            ], sessionID: sessionID))
            try receive(CopilotTestACP.sessionUpdate([
                "sessionUpdate": "tool_call_update", "toolCallId": toolID,
                "status": call.status, "rawOutput": call.result,
            ], sessionID: sessionID))
        }
        try receive(CopilotTestACP.textUpdate("# 確認結果\n", sessionID: sessionID, messageID: "final"))
        try receive(CopilotTestACP.textUpdate("2つのファイルを確認しました。", sessionID: sessionID, messageID: "final"))
        try receive(CopilotTestACP.sessionEvent("assistant.message", data: [
            "messageId": "final", "content": "# 確認結果\n2つのファイルを確認しました。", "toolRequests": [],
        ], sessionID: sessionID))
    }

    private func contains(_ text: String, in content: AgentContent) -> Bool {
        switch content {
        case .text(let value), .code(let value), .markdown(let value): value.contains(text)
        case .image: false
        }
    }
}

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
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsUnavailableInputWithoutSending() async throws {
        // 入力ごとに拒否理由を確認し、session/promptの送信回数が増えていないことを確かめる。
    }
}

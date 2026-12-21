import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotRequestTests {
    // CP-F-024：承認を求められた操作の対象と内容を実行前に確認でき、AgentBookがCLIの設定を上書きして自動承認しない。
    @Test(.timeLimit(.minutes(1)))
    func emitsApprovalRequestWithCommandBeforeExecution() async throws {
        let sessionID = "copilot-approval-session"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver(permissionRequest(id: 1, sessionID: sessionID, command: "git status --short"))
        if acp.responses.contains(where: { $0["error"] != nil }) { try acp.finishPrompt() }

        let events = try await collectRequests(adapter) { request in
            // CP-F-024 基準：CLIの自動承認を有効化せず、利用者の応答前には承認応答を送らない。
            let initialize = acp.requests.first { $0.method == "initialize" }
            let capabilities = initialize?.params["clientCapabilities"] as? [String: Any]
            let copilot = (capabilities?["_meta"] as? [String: Any])?["github.com/copilot"] as? [String: Any]
            #expect(copilot?["approveReadOnlyShellCommands"] as? Bool != true)
            #expect(acp.responses.isEmpty)
            // CP-F-024 基準：実行前にコマンド・理由・提示された許可範囲を確認できる。
            guard case .approval(let approval) = request.kind else {
                Issue.record("承認要求ではなく別の要求種別が届いた")
                try acp.finishPrompt()
                return
            }
            #expect(approval.command == "git status --short")
            #expect(approval.reason == "Run shell command")
            #expect(approval.details?.contains("git status --short") == true)
            #expect(approval.options == [
                AgentApprovalRequest.Option(id: "allow-once", label: "Allow once", isAllow: true),
                AgentApprovalRequest.Option(id: "allow-always", label: "Allow always", isAllow: true),
                AgentApprovalRequest.Option(id: "reject-once", label: "Reject once", isAllow: false),
                AgentApprovalRequest.Option(id: "reject-always", label: "Reject always", isAllow: false),
            ])
            try acp.finishPrompt()
        }
        // CP-F-024 基準：承認要求が届き、未応答のままターンが終わると未回答として解決される。
        try #require(events.count == 2)
        #expect(events[1].id == events[0].id)
        #expect(events[1].outcome == .unanswered)
    }

    // CP-F-025：Copilotが提示した許可範囲を区別して選べ、選んだ範囲だけが適用される。
    @Test(.timeLimit(.minutes(1)), arguments: ["allow-once", "allow-always"])
    func sendsAllowOptionAndAcceptsPendingCommandRequest(optionID: String) async throws {
        let result = try await runApprovalOption(rpcID: 1, optionID: optionID)

        // CP-F-025 基準：選んだ許可範囲のオプションIDだけを元の要求へ返し、許可済みになる。
        let sent = try #require(result.responses.first)
        #expect(result.responses.count == 1)
        #expect(sent["id"] as? Int == 1)
        let outcome = try #require((sent["result"] as? [String: Any])?["outcome"] as? [String: Any])
        #expect(outcome["outcome"] as? String == "selected")
        #expect(outcome["optionId"] as? String == optionID)
        #expect(result.resolved.id == result.requestID)
        #expect(result.resolved.outcome == .accepted)
    }

    // CP-F-026：操作を拒否すると対象の要求に拒否が伝わり、その操作は実行されない。
    @Test(.timeLimit(.minutes(1)), arguments: ["reject-once", "reject-always"])
    func sendsRejectOptionAndDeclinesPendingCommandRequest(optionID: String) async throws {
        let result = try await runApprovalOption(rpcID: "req-2", optionID: optionID)

        // CP-F-026 基準：拒否オプションIDだけを元の要求へ返し、拒否済みになる。
        let sent = try #require(result.responses.first)
        #expect(result.responses.count == 1)
        #expect(sent["id"] as? String == "req-2")
        let outcome = try #require((sent["result"] as? [String: Any])?["outcome"] as? [String: Any])
        #expect(outcome["outcome"] as? String == "selected")
        #expect(outcome["optionId"] as? String == optionID)
        #expect(result.resolved.id == result.requestID)
        #expect(result.resolved.outcome == .declined)
    }

    // CP-F-027：単一選択・複数選択・自由記述の質問が同時に届いても、各回答が対応する質問に渡る。
    @Test(.timeLimit(.minutes(1)))
    func answersSingleMultiAndFreeTextElicitationQuestions() async throws {
        let sessionID = "copilot-elicitation-session"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver(elicitationRequest(id: "q-req-1", sessionID: sessionID))
        if acp.responses.contains(where: { $0["error"] != nil }) { try acp.finishPrompt() }

        var receivedQuestions: [AgentQuestion]?
        let events = try await collectRequests(adapter) { request in
            #expect(request.questionMessage == "方針を確認させてください")
            guard case .questions(let questions) = request.kind else {
                Issue.record("質問要求ではなく別の要求種別が届いた")
                try acp.finishPrompt()
                return
            }
            receivedQuestions = questions
            try await adapter.respond(to: request.id, with: .answers([
                "q1": "Markdown", "q2": "macOS, iOS", "q3": "互換性を優先",
            ]))
            try acp.finishPrompt()
        }

        // CP-F-027 基準：initialize でフォーム質問対応を宣言し、3種類の設問が正しく届く。
        let initialize = acp.requests.first { $0.method == "initialize" }
        let capabilities = initialize?.params["clientCapabilities"] as? [String: Any]
        let elicitation = capabilities?["elicitation"] as? [String: Any]
        #expect(elicitation?["form"] is [String: Any])
        let questions = try #require(receivedQuestions)
        #expect(questions.map(\.id) == ["q1", "q2", "q3"])
        #expect(questions.first?.prompt == "出力形式を選んでください")
        #expect(!questions[0].isMultiSelect && questions[0].options.map(\.label) == ["JSON", "Markdown"])
        #expect(questions[1].isMultiSelect && questions[1].options.map(\.label) == ["macOS", "Linux", "iOS"])
        #expect(!questions[2].isMultiSelect && questions[2].options.isEmpty)

        // CP-F-027 基準：各設問IDに対応する回答が action: accept で元の要求へ返り、回答済みになる。
        let sent = try #require(acp.responses.first)
        #expect(acp.responses.count == 1 && sent["id"] as? String == "q-req-1")
        let payload = try #require(sent["result"] as? [String: Any])
        #expect(payload["action"] as? String == "accept")
        let content = try #require(payload["content"] as? [String: Any])
        #expect(content["q1"] as? String == "markdown")
        #expect(content["q2"] as? [String] == ["macos", "ios"])
        #expect(content["q3"] as? String == "互換性を優先")
        #expect(events.last?.id == events.first?.id && events.last?.outcome == .answered)
    }

    // CP-F-028：質問への回答の辞退とキャンセルが別の意思として伝わり、空の回答として送られない。
    @Test(.timeLimit(.minutes(1)))
    func distinguishesDeclinedAndCancelledElicitationResponses() async throws {
        let cases: [(response: AgentResponse, action: String, outcome: AgentRequestOutcome)] = [
            (.declineQuestions, "decline", .declined),
            (.cancelQuestions, "cancel", .cancelled),
        ]
        for (index, item) in cases.enumerated() {
            let sessionID = "copilot-elicitation-dismiss-\(index)"
            let rpcID = "dismiss-\(index)"
            let acp = CopilotTestACP()
            let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
            defer { adapter.close() }
            try acp.deliver(elicitationRequest(id: rpcID, sessionID: sessionID))
            if acp.responses.contains(where: { $0["error"] != nil }) { try acp.finishPrompt() }

            let events = try await collectRequests(adapter) { request in
                #expect(request.allowsDismiss)
                try await adapter.respond(to: request.id, with: item.response)
                try acp.finishPrompt()
            }

            // CP-F-028 基準：辞退とキャンセルで異なる action を返し、content を含めず対応する状態になる。
            let sent = try #require(acp.responses.first)
            #expect(acp.responses.count == 1 && sent["id"] as? String == rpcID)
            let payload = try #require(sent["result"] as? [String: Any])
            #expect(payload["action"] as? String == item.action)
            #expect(payload["content"] == nil)
            #expect(events.last?.id == events.first?.id && events.last?.outcome == item.outcome)
        }
    }

    private func startHeldTurn(acp: CopilotTestACP, sessionID: String) async throws -> CopilotAdapter {
        let promptReady = AsyncStream<Void>.makeStream()
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize": return .result(["protocolVersion": 1])
            case "session/new": return .result(["sessionId": sessionID])
            case "session/prompt":
                promptReady.continuation.yield(())
                return .holdPrompt
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("確認コマンドを実行して")])
        var iterator = promptReady.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        promptReady.continuation.finish()
        return adapter
    }

    private func runApprovalOption(
        rpcID: Any,
        optionID: String
    ) async throws -> (responses: [[String: Any]], requestID: String, resolved: AgentRequest) {
        let sessionID = "copilot-approval-response"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver(permissionRequest(id: rpcID, sessionID: sessionID, command: "echo check"))
        if acp.responses.contains(where: { $0["error"] != nil }) { try acp.finishPrompt() }

        let events = try await collectRequests(adapter) { request in
            try await adapter.respond(to: request.id, with: .approvalOption(id: optionID))
            try acp.finishPrompt()
        }
        let pending = try #require(events.first)
        let resolved = try #require(events.last)
        return (acp.responses, pending.id, resolved)
    }

    private func collectRequests(
        _ adapter: CopilotAdapter,
        onPending: @MainActor (AgentRequest) async throws -> Void
    ) async throws -> [AgentRequest] {
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            adapter.close()
        }
        defer { timeout.cancel() }

        var requests: [AgentRequest] = []
        for await event in adapter.events {
            switch event {
            case .output(.request(let request)):
                requests.append(request)
                if request.outcome == nil { try await onPending(request) }
            case .completed:
                return requests
            case .failed(let reason):
                throw AgentError(.adapterFailed, reason)
            case .interrupted:
                throw AgentError(.adapterFailed, "ターンが中断された。")
            default:
                break
            }
        }
        throw AgentError(.adapterFailed, "ターン完了前に接続が終了した。")
    }

    private func permissionRequest(id: Any, sessionID: String, command: String) -> [String: Any] {
        [
            "jsonrpc": "2.0", "id": id, "method": "session/request_permission",
            "params": [
                "sessionId": sessionID,
                "toolCall": [
                    "toolCallId": "exec-1", "title": "Run shell command",
                    "kind": "execute", "rawInput": ["command": command],
                ],
                "options": [
                    ["optionId": "allow-once", "name": "Allow once", "kind": "allow_once"],
                    ["optionId": "allow-always", "name": "Allow always", "kind": "allow_always"],
                    ["optionId": "reject-once", "name": "Reject once", "kind": "reject_once"],
                    ["optionId": "reject-always", "name": "Reject always", "kind": "reject_always"],
                ],
                "_meta": ["github.com/copilot": ["readOnly": true]],
            ],
        ]
    }

    private func elicitationRequest(id: Any, sessionID: String) -> [String: Any] {
        [
            "jsonrpc": "2.0", "id": id, "method": "elicitation/create",
            "params": [
                "sessionId": sessionID, "mode": "form", "message": "方針を確認させてください",
                "requestedSchema": [
                    "type": "object",
                    "properties": [
                        "q1": [
                            "type": "string", "title": "出力形式を選んでください",
                            "oneOf": [["const": "json", "title": "JSON"], ["const": "markdown", "title": "Markdown"]],
                        ],
                        "q2": [
                            "type": "array", "title": "対象環境を選んでください",
                            "items": ["anyOf": [
                                ["const": "macos", "title": "macOS"],
                                ["const": "linux", "title": "Linux"],
                                ["const": "ios", "title": "iOS"],
                            ]],
                        ],
                        "q3": ["type": "string", "title": "補足メモを入力してください"],
                    ],
                ],
            ],
        ]
    }
}

extension CopilotRequestTests {
    // CP-F-044：未対応の要求には元のIDでエラーを返し、利用者に承認や回答を求めない。
    @Test(.timeLimit(.minutes(1)))
    func rejectsUnsupportedRequestWithoutPromptingUser() async throws {
        let sessionID = "copilot-unsupported-request"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver([
            "jsonrpc": "2.0", "id": "unknown-1", "method": "session/unknown",
            "params": ["sessionId": sessionID],
        ])
        try acp.finishPrompt()
        let events = try await collectRequests(adapter) { _ in }

        // CP-F-044 基準：要求イベントはなく、同じIDに -32601 を1回だけ返す。
        #expect(events.isEmpty)
        try #require(acp.responses.count == 1)
        let response = acp.responses[0]
        #expect(response["id"] as? String == "unknown-1")
        #expect((response["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(response["result"] == nil)
    }

    // CP-F-029：必須の回答が欠けている場合や選択が無効な場合は送信せず、回答を修正できる。
    @Test(.timeLimit(.minutes(1)))
    func rejectsIncompleteOrMismatchedElicitationResponse() async throws {
        let sessionID = "copilot-elicitation-invalid"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver(elicitationRequest(id: "q-invalid", sessionID: sessionID))

        let events = try await collectRequests(adapter) { request in
            let invalids: [[String: String]] = [
                ["q1": "Markdown", "q2": "macOS"],
                ["q1": "YAML", "q2": "macOS", "q3": "メモ"],
                ["q1": "Markdown", "q2": "macOS, Windows", "q3": "メモ"],
            ]
            // CP-F-029 基準：必須欠落・無効選択は .invalidInput で拒否し、CLIへ送信しない。
            for invalid in invalids {
                await #expect {
                    try await adapter.respond(to: request.id, with: .answers(invalid))
                } throws: { ($0 as? AgentError)?.code == .invalidInput }
            }
            #expect(acp.responses.isEmpty)

            // CP-F-029 基準：同じ要求へ正しい回答を送り直すと受理され、1回だけ送信される。
            try await adapter.respond(to: request.id, with: .answers([
                "q1": "Markdown", "q2": "macOS", "q3": "修正済み",
            ]))
            try acp.finishPrompt()
        }
        #expect(acp.responses.count == 1)
        #expect(events.last?.outcome == .answered)
    }

    // CP-F-030：回答済み・終了済みの要求に再度応答しても、二重送信されず、別の要求の回答にもならない。
    @Test(.timeLimit(.minutes(1)))
    func rejectsResponsesToResolvedRequests() async throws {
        let sessionID = "copilot-resolved-request"
        let acp = CopilotTestACP()
        let adapter = try await startHeldTurn(acp: acp, sessionID: sessionID)
        defer { adapter.close() }
        try acp.deliver(permissionRequest(id: "perm-1", sessionID: sessionID, command: "ls"))
        try acp.deliver(permissionRequest(id: "perm-2", sessionID: sessionID, command: "pwd"))

        var seen: [String] = []
        _ = try await collectRequests(adapter) { request in
            seen.append(request.id)
            guard seen.count == 2 else { return }
            try await adapter.respond(to: seen[0], with: .approvalOption(id: "allow-once"))

            // CP-F-030 基準：回答済みの要求への再応答は .notFound で拒否し、送信回数も別要求も変わらない。
            await #expect {
                try await adapter.respond(to: seen[0], with: .approvalOption(id: "reject-once"))
            } throws: { ($0 as? AgentError)?.code == .notFound }
            #expect(acp.responses.count == 1)
            try acp.finishPrompt()
        }

        // CP-F-030 基準：ターン終了で未回答解消された要求への応答も .notFound で拒否し送信しない。
        try #require(seen.count == 2)
        await #expect {
            try await adapter.respond(to: seen[1], with: .approvalOption(id: "allow-once"))
        } throws: { ($0 as? AgentError)?.code == .notFound }
        #expect(acp.responses.count == 1)
    }
}

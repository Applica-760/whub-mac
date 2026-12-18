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
    @Test(.disabled("未作成"))
    func answersSingleMultiAndFreeTextElicitationQuestions() async throws {
        // 1つのフォームに異なる種類の設問を入れ、各回答が設問IDと対応して元の要求に返ることを確認する。
    }

    // CP-F-028：質問への回答の辞退とキャンセルが別の意思として伝わり、空の回答として送られない。
    @Test(.disabled("未作成"))
    func distinguishesDeclinedAndCancelledElicitationResponses() async throws {
        // 辞退とキャンセルで異なるアクションを返し、どちらも空の回答として承諾しないことを確認する。
    }

    // CP-F-029：必須の回答が欠けている場合や選択が無効な場合は送信せず、回答を修正できる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsIncompleteOrMismatchedElicitationResponse() async throws {
        // 不正な回答を送信せずに理由を返し、同じ要求が修正後の回答を受け付けることを確認する。
    }

    // CP-F-030：回答済み・終了済みの要求に再度応答しても、二重送信されず、別の要求の回答にもならない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsResponsesToResolvedRequests() async throws {
        // 解決済みのIDでの再操作を拒否し、送信回数も別の保留中の要求も変わらないことを確認する。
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
}

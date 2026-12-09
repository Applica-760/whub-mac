import Foundation
import Testing
@testable import WhubAgent

// 未作成：AG-F-008：質問に単一選択・複数選択・自由記述を含む回答を返すと、各回答が対応する質問の回答として `agy` に届く。
@Suite @MainActor
struct AntigravityRequestTests {
    // AG-F-005：コマンド実行の承認を求められたとき、実行前にコマンドを確認できる承認要求が届く。
    // - 前提：標準ACPの session/request_permission（toolCall.rawInput.command）を仮定する（実機ペイロードは未確認）。
    @Test(.timeLimit(.minutes(1)))
    func emitsApprovalRequestWithCommandBeforeExecution() async throws {
        let sessionID = "approval-session"
        let promptStarted = AsyncStream<Void>.makeStream()
        let releasePrompt = AsyncStream<Void>.makeStream()
        var promptFinished = false
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                promptStarted.continuation.yield(())
                var signals = releasePrompt.stream.makeAsyncIterator()
                guard await signals.next() != nil else { throw CancellationError() }
                promptFinished = true
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        })
        let adapter = AntigravityAdapter(client: client)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            releasePrompt.continuation.finish()
            adapter.close()
        }
        defer {
            timeout.cancel()
            promptStarted.continuation.finish()
            releasePrompt.continuation.finish()
            adapter.close()
        }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("ファイル一覧を確認して")])

        var started = promptStarted.stream.makeAsyncIterator()
        try #require(await started.next() != nil)

        let permissionLine = try permissionRequestLine(id: 1, sessionID: sessionID, command: "ls -la")
        try client.receive(permissionLine)
        // 同一 rpcID の重複受信で承認要求が二重送出されないことも確認する。
        try client.receive(permissionLine)

        var receivedRequests: [AgentRequest] = []
        for await event in adapter.events {
            switch event {
            case .output(.request(let request)):
                receivedRequests.append(request)
                if receivedRequests.count == 1 {
                    // AG-F-005 基準：コマンドの実行・ターン完了前に未回答の承認要求が届く。
                    #expect(!promptFinished)
                    #expect(request.outcome == nil)
                    guard case .approval(let approval) = request.kind else {
                        Issue.record("承認要求ではなく別の要求種別が届いた")
                        return
                    }
                    // AG-F-005 基準：承認要求から実行予定のコマンド・内容・詳細を確認できる。
                    #expect(approval.command == "ls -la")
                    #expect(approval.reason == "コマンドを実行")
                    #expect(approval.details?.contains("ls -la") == true)
                    releasePrompt.continuation.yield(())
                }
            case .completed:
                // 未回答のままターンが終わると、同じ承認要求が未回答終了（.unanswered）へ更新される。
                #expect(receivedRequests.count == 2)
                #expect(receivedRequests[1].id == receivedRequests[0].id)
                #expect(receivedRequests[1].outcome == .unanswered)
                return
            case .failed(let message):
                Issue.record("承認要求の検証中にターンが失敗した。\(message)")
                return
            case .interrupted:
                Issue.record("承認要求の検証中にターンが中断された")
                return
            default:
                break
            }
        }
        Issue.record("承認要求を受信する前に接続が終了した")
    }

    // AG-F-005 境界条件：別セッションや未対応のサーバー要求は承認要求として流さず、-32601 エラーを返す。
    @Test(.timeLimit(.minutes(1)))
    func rejectsForeignSessionAndUnsupportedServerRequests() async throws {
        let sessionID = "approval-session"
        let promptStarted = AsyncStream<Void>.makeStream()
        let releasePrompt = AsyncStream<Void>.makeStream()
        var written: [[String: Any]] = []
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                promptStarted.continuation.yield(())
                var signals = releasePrompt.stream.makeAsyncIterator()
                guard await signals.next() != nil else { throw CancellationError() }
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        }, write: { message in
            written.append(message)
        })
        let adapter = AntigravityAdapter(client: client)
        defer {
            promptStarted.continuation.finish()
            releasePrompt.continuation.finish()
            adapter.close()
        }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("test")])

        var started = promptStarted.stream.makeAsyncIterator()
        try #require(await started.next() != nil)

        try client.receive(try permissionRequestLine(id: 2, sessionID: "other-session",
                                                     toolCallID: "exec-2", title: "別セッション", command: "echo other"))
        try client.receive(try jsonLine([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "fs/read_text_file",
            "params": ["sessionId": sessionID, "path": "sample.txt"],
        ]))
        releasePrompt.continuation.yield(())

        var receivedRequests: [AgentRequest] = []
        for await event in adapter.events {
            switch event {
            case .output(.request(let request)):
                receivedRequests.append(request)
            case .completed:
                #expect(receivedRequests.isEmpty)
                #expect(written.count == 2)
                #expect(written[0]["id"] as? Int == 2)
                #expect((written[0]["error"] as? [String: Any])?["code"] as? Int == -32601)
                #expect(written[1]["id"] as? Int == 3)
                #expect((written[1]["error"] as? [String: Any])?["code"] as? Int == -32601)
                return
            case .failed(let message):
                Issue.record("境界条件の検証中にターンが失敗した。\(message)")
                return
            case .interrupted:
                Issue.record("境界条件の検証中にターンが中断された")
                return
            default:
                break
            }
        }
        Issue.record("ターン完了前に接続が終了した")
    }

    // AG-F-006：コマンド実行を許可すると、許可オプションの JSON-RPC 応答が送られ、要求が許可済みになる。
    // - 前提：標準ACPの session/request_permission 応答（outcome.outcome == "selected", optionId）を仮定する。
    @Test(.timeLimit(.minutes(1)))
    func sendsAllowOptionAndAcceptsPendingCommandRequest() async throws {
        let result = try await runApprovalResponse(rpcID: 1, allow: true)

        // AG-F-006 基準：許可オプションの optionId と数値の要求 ID を保った JSON-RPC 応答が送られる。
        let sent = try #require(result.written.first)
        #expect(result.written.count == 1)
        #expect(sent["jsonrpc"] as? String == "2.0")
        #expect(sent["id"] as? Int == 1)
        let outcome = try #require((sent["result"] as? [String: Any])?["outcome"] as? [String: Any])
        #expect(outcome["outcome"] as? String == "selected")
        #expect(outcome["optionId"] as? String == "opt-allow")

        // AG-F-006 基準：要求が許可済みになり、回答済み要求への再応答は未検出エラーになる。
        #expect(result.resolved.id == result.requestID)
        #expect(result.resolved.outcome == .accepted)
        #expect(result.retryErrorCode == .notFound)
    }

    // AG-F-007：コマンド実行を拒否すると、拒否オプションの JSON-RPC 応答が送られ、要求が拒否済みになる。
    // - 前提：要求 ID は文字列で届く場合があるため、文字列 ID の型を保って応答する（Issue #164 Log Plan 0 観測）。
    @Test(.timeLimit(.minutes(1)))
    func sendsRejectOptionAndDeclinesPendingCommandRequest() async throws {
        let result = try await runApprovalResponse(rpcID: "req-2", allow: false)

        // AG-F-007 基準：拒否オプションの optionId と文字列の要求 ID を保った JSON-RPC 応答が送られる。
        let sent = try #require(result.written.first)
        #expect(result.written.count == 1)
        #expect(sent["jsonrpc"] as? String == "2.0")
        #expect(sent["id"] as? String == "req-2")
        let outcome = try #require((sent["result"] as? [String: Any])?["outcome"] as? [String: Any])
        #expect(outcome["outcome"] as? String == "selected")
        #expect(outcome["optionId"] as? String == "opt-reject")

        // AG-F-007 基準：要求が拒否済みになる。
        #expect(result.resolved.id == result.requestID)
        #expect(result.resolved.outcome == .declined)
    }

    // AG-F-006/007 境界条件：未知の要求 ID や種別不一致の回答では応答を送らずエラーにする。
    @Test(.timeLimit(.minutes(1)))
    func rejectsUnknownOrMismatchedApprovalResponse() async throws {
        let sessionID = "invalid-response-session"
        let promptStarted = AsyncStream<Void>.makeStream()
        let releasePrompt = AsyncStream<Void>.makeStream()
        var written: [[String: Any]] = []
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                promptStarted.continuation.yield(())
                var signals = releasePrompt.stream.makeAsyncIterator()
                guard await signals.next() != nil else { throw CancellationError() }
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        }, write: { message in
            written.append(message)
        })
        let adapter = AntigravityAdapter(client: client)
        defer {
            promptStarted.continuation.finish()
            releasePrompt.continuation.finish()
            adapter.close()
        }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("test")])

        var started = promptStarted.stream.makeAsyncIterator()
        try #require(await started.next() != nil)

        do {
            try await adapter.respond(to: "missing-request", with: .approval(allow: true))
            Issue.record("存在しない要求 ID への応答が成功した")
        } catch let error as AgentError {
            #expect(error.code == .notFound)
        }

        try client.receive(try permissionRequestLine(id: 9, sessionID: sessionID, toolCallID: "exec-9", command: "pwd"))

        for await event in adapter.events {
            if case .output(.request(let request)) = event {
                do {
                    try await adapter.respond(to: request.id, with: .answers(["q1": "yes"]))
                    Issue.record("承認要求に対する質問回答が成功した")
                } catch let error as AgentError {
                    #expect(error.code == .invalidInput)
                }
                #expect(written.isEmpty)
                releasePrompt.continuation.yield(())
                return
            }
        }
        Issue.record("承認要求を受信する前に接続が終了した")
    }

    private struct ApprovalResponseResult {
        let written: [[String: Any]]
        let requestID: String
        let resolved: AgentRequest
        let retryErrorCode: AgentError.Code?
    }

    private func runApprovalResponse(rpcID: Any, allow: Bool) async throws -> ApprovalResponseResult {
        let sessionID = "approval-response-session"
        let promptStarted = AsyncStream<Void>.makeStream()
        let releasePrompt = AsyncStream<Void>.makeStream()
        var written: [[String: Any]] = []
        let client = AntigravityClient(request: { method, _, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                return ["sessionId": sessionID]
            case "session/prompt":
                promptStarted.continuation.yield(())
                var signals = releasePrompt.stream.makeAsyncIterator()
                guard await signals.next() != nil else { throw CancellationError() }
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACPメッセージを受け取った。\(method)")
            }
        }, write: { message in
            written.append(message)
        })
        let adapter = AntigravityAdapter(client: client)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            releasePrompt.continuation.finish()
            adapter.close()
        }
        defer {
            timeout.cancel()
            promptStarted.continuation.finish()
            releasePrompt.continuation.finish()
            adapter.close()
        }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("確認コマンドを実行して")])

        var started = promptStarted.stream.makeAsyncIterator()
        try #require(await started.next() != nil)

        try client.receive(try permissionRequestLine(id: rpcID, sessionID: sessionID, command: "echo check"))

        var requestID: String?
        var resolvedRequest: AgentRequest?
        var retryErrorCode: AgentError.Code?
        for await event in adapter.events {
            switch event {
            case .output(.request(let request)) where request.outcome == nil:
                requestID = request.id
                try await adapter.respond(to: request.id, with: .approval(allow: allow))
                // ターン実行中（finish 前）に同じ要求へ再応答しても未検出エラーになることを確認する。
                do {
                    try await adapter.respond(to: request.id, with: .approval(allow: allow))
                    retryErrorCode = nil
                } catch let error as AgentError {
                    retryErrorCode = error.code
                }
                releasePrompt.continuation.yield(())
            case .output(.request(let request)) where request.outcome != nil:
                resolvedRequest = request
            case .completed:
                let id = try #require(requestID)
                let resolved = try #require(resolvedRequest)
                return ApprovalResponseResult(written: written, requestID: id, resolved: resolved,
                                              retryErrorCode: retryErrorCode)
            case .failed(let message):
                throw AgentError(.adapterFailed, "承認応答のターンが失敗した。\(message)")
            case .interrupted:
                throw AgentError(.adapterFailed, "承認応答のターンが中断された。")
            default:
                break
            }
        }
        throw AgentError(.adapterFailed, "ターン完了前に接続が終了した。")
    }

    private func permissionRequestLine(
        id: Any,
        sessionID: String,
        toolCallID: String = "exec-1",
        title: String = "コマンドを実行",
        command: String
    ) throws -> Data {
        try jsonLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/request_permission",
            "params": [
                "sessionId": sessionID,
                "toolCall": [
                    "toolCallId": toolCallID,
                    "title": title,
                    "kind": "execute",
                    "rawInput": ["command": command],
                ],
                "options": [
                    ["optionId": "opt-allow", "name": "今回のみ許可", "kind": "allow_once"],
                    ["optionId": "opt-reject", "name": "拒否", "kind": "reject_once"],
                ],
            ],
        ])
    }

    private func jsonLine(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

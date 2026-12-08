import Foundation
import Testing
@testable import WhubAgent

// 未作成：AG-F-006：コマンド実行を許可すると、その要求のコマンドが実行される。
// 未作成：AG-F-007：コマンド実行を拒否すると、その要求のコマンドは実行されない。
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

        let permissionLine = try jsonLine([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "session/request_permission",
            "params": [
                "sessionId": sessionID,
                "toolCall": [
                    "toolCallId": "exec-1",
                    "title": "コマンドを実行",
                    "kind": "execute",
                    "rawInput": ["command": "ls -la"],
                ],
                "options": [
                    ["optionId": "allow_once", "name": "許可", "kind": "allow_once"],
                    ["optionId": "reject_once", "name": "拒否", "kind": "reject_once"],
                ],
            ],
        ])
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

        try client.receive(try jsonLine([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "session/request_permission",
            "params": [
                "sessionId": "other-session",
                "toolCall": ["toolCallId": "exec-2", "title": "別セッション", "rawInput": ["command": "rm -rf /"]],
            ],
        ]))
        try client.receive(try jsonLine([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "fs/read_text_file",
            "params": ["sessionId": sessionID, "path": "/etc/hosts"],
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

    private func jsonLine(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotInterruptTests {
    // CP-F-021：依頼を中断すると実行が止まり、受信済みの内容を残して同じ会話で次の依頼を送れる。
    // - 前提：確定前の回答文は表示せず破棄する。
    @Test(.timeLimit(.minutes(1)))
    func interruptsRunningACPTurn() async throws {
        let sessionID = "copilot-interrupt-session"
        let acp = CopilotTestACP()
        var prompts = 0
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                prompts += 1
                guard prompts == 1 else { return .result(["stopReason": "end_turn"]) }
                try Self.sendReadThenPartialAnswer(to: receive, sessionID: sessionID)
                return .holdPrompt
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("ファイルを確認して")])
        let outputs = try await interruptAfterToolResult(adapter, acp: acp, sessionID: sessionID)
        let messages = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output else { return nil }
            return message
        }

        // CP-F-021 基準：実行中の会話へ中断を1回だけ伝え、ターンは中断で終わる。
        #expect(acp.notifications.map(\.method) == ["session/cancel"])
        #expect(acp.notifications.first?.params["sessionId"] as? String == sessionID)
        // CP-F-021 基準：中断前の進捗とツール結果は残り、確定前の回答文と中断の案内は回答に出ない。
        #expect(messages.map(\.role) == [.progress])
        #expect(outputs.contains { output in
            guard case .toolUse(let use) = output else { return false }
            return use.status == .completed
        })

        try await adapter.send([.text("続けて")])
        _ = try await collectTurn(adapter)
        // CP-F-021 基準：次の依頼は同じ会話に送られ、通常どおり完了する。
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        let sessions = acp.requests.filter { $0.method == "session/prompt" }.compactMap { $0.params["sessionId"] as? String }
        #expect(sessions == [sessionID, sessionID])
    }

    // CP-F-021 境界条件：会話の開始前に中断すると、依頼も中断の通知も送らずに中断として終わる。
    @Test(.timeLimit(.minutes(1)))
    func interruptsTurnBeforePromptStartsWithoutSendingRPC() async throws {
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize": .result(["protocolVersion": 1])
            case "session/new": .result(["sessionId": "copilot-early-interrupt"])
            case "session/prompt": .result(["stopReason": "end_turn"])
            default: throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            adapter.close()
        }
        defer {
            timeout.cancel()
            adapter.close()
        }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        try await adapter.send([.text("確認して")])
        try await adapter.interrupt()

        for await event in adapter.events {
            switch event {
            case .interrupted:
                // CP-F-021 基準：依頼も中断の通知も送らず、ターンは中断として終わる。
                #expect(!acp.requests.contains { $0.method == "session/prompt" })
                #expect(acp.notifications.isEmpty)
                return
            case .completed, .failed:
                Issue.record("会話の開始前に中断したターンが中断以外で終わった")
                return
            default:
                break
            }
        }
        Issue.record("ターンの中断を受信する前に接続が終了した")
    }

    // ツール結果が届いた時点で中断し、CLIが返す中断の案内と cancelled を流して、ターン終了までの出力を返す。
    private func interruptAfterToolResult(_ adapter: CopilotAdapter, acp: CopilotTestACP,
                                          sessionID: String) async throws -> [AgentOutput] {
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            adapter.close()
        }
        defer { timeout.cancel() }

        var outputs: [AgentOutput] = []
        for await event in adapter.events {
            switch event {
            case .output(let output):
                outputs.append(output)
                guard case .toolUse(let use) = output, use.status == .completed else { continue }
                try await adapter.interrupt()
                try acp.finishPrompt(stopReason: "cancelled", after: [
                    CopilotTestACP.textUpdate("Info: Operation cancelled by user", sessionID: sessionID),
                ])
            case .interrupted:
                return outputs
            case .completed, .failed:
                throw AgentError(.adapterFailed, "中断を指示したターンが中断以外で終わった")
            default:
                break
            }
        }
        throw AgentError(.adapterFailed, "ターンの中断を受信する前に接続が終了した")
    }

    private static func sendReadThenPartialAnswer(to receive: CopilotAdapter.Incoming, sessionID: String) throws {
        let path = "/workspace/sample.txt"
        try receive(CopilotTestACP.textUpdate("ファイルを確認します。", sessionID: sessionID, messageID: "progress"))
        try receive(CopilotTestACP.sessionEvent("assistant.message", data: [
            "messageId": "progress", "content": "ファイルを確認します。",
            "toolRequests": [["toolCallId": "read", "name": "view", "arguments": ["path": path], "type": "function"]],
        ], sessionID: sessionID))
        try receive(CopilotTestACP.sessionUpdate([
            "sessionUpdate": "tool_call", "toolCallId": "read", "title": "Viewing sample.txt",
            "kind": "read", "status": "pending", "rawInput": ["path": path],
        ], sessionID: sessionID))
        try receive(CopilotTestACP.sessionUpdate([
            "sessionUpdate": "tool_call_update", "toolCallId": "read",
            "status": "completed", "rawOutput": ["content": "確認用の本文"],
        ], sessionID: sessionID))
        try receive(CopilotTestACP.textUpdate("確定前の回答", sessionID: sessionID, messageID: "final"))
    }
}

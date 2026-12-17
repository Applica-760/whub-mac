import Foundation
import Testing
@testable import WhubAgent

@MainActor
final class CopilotTestACP {
    enum Reply {
        case result([String: Any])
        case error(code: Int, message: String)
    }

    private(set) var requests: [(method: String, params: [String: Any])] = []

    func makeAdapter(startError: AgentError? = nil,
                     reply: @escaping (String, CopilotAdapter.Incoming) throws -> Reply) -> CopilotAdapter {
        CopilotAdapter(start: { _ in
            if let startError { throw startError }
        }, write: { message, receive in
            let method = try #require(message["method"] as? String)
            let params = try #require(message["params"] as? [String: Any])
            let id = try #require(message["id"])
            self.requests.append((method, params))
            var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
            switch try reply(method, receive) {
            case .result(let result): response["result"] = result
            case .error(let code, let message): response["error"] = ["code": code, "message": message]
            }
            try receive(JSONSerialization.data(withJSONObject: response))
        })
    }

    static func textUpdate(_ text: String, sessionID: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "session/update",
            "params": [
                "sessionId": sessionID,
                "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": text]],
            ],
        ])
    }
}

@MainActor
func collectTurn(_ adapter: CopilotAdapter) async throws -> [AgentOutput] {
    let timeout = Task {
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        adapter.close()
    }
    defer { timeout.cancel() }

    var outputs: [AgentOutput] = []
    for await event in adapter.events {
        switch event {
        case .output(let output): outputs.append(output)
        case .completed: return outputs
        case .failed(let reason): throw AgentError(.adapterFailed, reason)
        case .interrupted: throw AgentError(.adapterFailed, "Copilotのターンが中断されました。")
        default: break
        }
    }
    throw AgentError(.adapterFailed, "Copilotのターン完了前にイベントの受信が終了しました。")
}

// Copilotの各Suiteで使うテスト補助の設計。実装は各機能のテストに必要な分から始める。
// 将来はAntigravityClientのJSON-RPC送受信・応答の照合・切断処理を
// WhubAgent/Adapter/ACPClient.swift に切り出し、起動設定・初期化内容・通知の解釈は各Agentに残す。
// その場合もテスト側はmakeAdapterで通信を差し替え、Antigravityのテストとは共有しない。

// @MainActor final class CopilotTestACP
//   func holdPrompt() -> CopilotPromptGate
//     要求の到着を待ち、追送や中断の操作が済むまで応答を保留する。
//   func push(_ update: [String: Any]) throws
//   func pushSessionEvent(_ type: String, data: [String: Any]) throws
//     ACP標準のsession/updateとCopilot固有の通知をそれぞれ受信処理に渡す。
//   func ask(_ method: String, _ params: [String: Any]) async throws -> [String: Any]
//     承認・質問を発行し、同じ要求IDへの応答を期限付きで待つ。
//   func disconnect(reason: String)
//     応答待ちの途中でCLIが終了した状態を再現する。

// enum CopilotUpdate
//   static func toolCall(id: String, status: String) -> [String: Any]
//   static func usage(used: Int, size: Int) -> [String: Any]
//     ライブ受信と履歴復元で同じ形式の通知を組み立てる。

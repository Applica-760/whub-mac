// Copilotの各Suiteで使うテスト補助の設計。実装は各機能のテストに必要な分から始める。
// 将来はAntigravityClientのJSON-RPC送受信・応答の照合・切断処理を
// WhubAgent/Adapter/ACPClient.swift に切り出し、起動設定・初期化内容・通知の解釈は各Agentに残す。
// その場合もテスト側はmakeAdapterで通信を差し替え、Antigravityのテストとは共有しない。

// @MainActor final class CopilotTestACP
//   func makeAdapter() -> CopilotAdapter
//     テストごとに独立した通信相手を接続し、実際のCLIは起動しない。
//   var requests: [(method: String, params: [String: Any])]
//     送信順と回数、送信していないことを検査できるようにする。
//   func reply(to method: String, with result: [String: Any])
//   func fail(_ method: String, with error: AgentError)
//     指定した要求に対する成功・失敗を到着順に返す。
//   func holdPrompt() -> CopilotPromptGate
//     要求の到着を待ち、追送や中断の操作が済むまで応答を保留する。
//   func push(_ update: [String: Any]) throws
//   func pushSessionEvent(_ type: String, data: [String: Any]) throws
//     ACP標準のsession/updateとCopilot固有の通知をそれぞれ受信処理に渡す。
//   func ask(_ method: String, _ params: [String: Any]) async throws -> [String: Any]
//     承認・質問を発行し、同じ要求IDへの応答を期限付きで待つ。
//   func disconnect(reason: String)
//     応答待ちの途中でCLIが終了した状態を再現する。

// func collectTurn(_ adapter: CopilotAdapter) async throws -> CopilotTurnResult
//   完了・失敗・中断まで期限付きでイベントを集め、途中の出力と終了理由を返す。

// enum CopilotUpdate
//   static func text(_ value: String) -> [String: Any]
//   static func toolCall(id: String, status: String) -> [String: Any]
//   static func usage(used: Int, size: Int) -> [String: Any]
//     ライブ受信と履歴復元で同じ形式の通知を組み立てる。

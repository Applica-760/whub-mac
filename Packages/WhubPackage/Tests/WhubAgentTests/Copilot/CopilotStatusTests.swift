import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotStatusTests {
    // CP-F-035：現在の会話の総容量から使用量を引いたコンテキスト残量を確認でき、未取得と残量ゼロを区別できる。
    @Test(.timeLimit(.minutes(1)))
    func reportsLatestSessionUsageAsStatusContent() async throws {
        let sessionID = "copilot-status-session"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize": .result(["protocolVersion": 1])
            case "session/new": .result(["sessionId": sessionID])
            default: throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let unreported = try await Self.statusText(from: adapter)
        // CP-F-035 基準：usage_update の受信前は未取得として示し、残量ゼロと区別できる。
        #expect(unreported.contains("Not reported"))
        #expect(!unreported.contains("0%"))

        try acp.deliver(Self.usageUpdate(sessionID: sessionID, used: 100, size: 800))
        try acp.deliver(Self.usageUpdate(sessionID: sessionID, used: 200, size: 800))
        try acp.deliver(Self.usageUpdate(sessionID: "other-session", used: 700, size: 800))
        let remaining = try await Self.statusText(from: adapter)
        // CP-F-035 基準：現在セッションの最新 usage_update から残量を算出し、別セッションの通知を混ぜない。
        #expect(remaining.contains("75%"))
        #expect(remaining.contains("200"))
        #expect(remaining.contains("800"))
        #expect(!remaining.contains("700"))

        try acp.deliver(Self.usageUpdate(sessionID: sessionID, used: 800, size: 800))
        let exhausted = try await Self.statusText(from: adapter)
        // CP-F-035 基準：総容量を使い切った場合は 0% として示し、未取得の表示と区別できる。
        #expect(exhausted.contains("0%"))
        #expect(exhausted.contains("800"))
        #expect(!exhausted.contains("Not reported"))
        #expect(exhausted != unreported)
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        #expect(!acp.requests.contains { $0.method == "session/prompt" })

        adapter.close()
        for await event in adapter.events {
            Issue.record("利用状況の取得で想定外のイベントを受信した: \(event)")
        }
    }

    private static func statusText(from adapter: CopilotAdapter) async throws -> String {
        let content = try await adapter.loadStatus()
        guard case .code(let text) = try #require(content.first) else {
            throw AgentError(.adapterFailed, "状態が整形済みテキスト(.code)として返らなかった")
        }
        return text
    }

    private static func usageUpdate(sessionID: String, used: Int, size: Int) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": [
                "sessionId": sessionID,
                "update": ["sessionUpdate": "usage_update", "used": used, "size": size],
            ],
        ]
    }
}

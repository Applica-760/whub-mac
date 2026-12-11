import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AntigravityStatusTests {
    // AG-F-012：`agy` が報告した利用量を、そのセッションの状態として取得できる。
    @Test(.timeLimit(.minutes(1)))
    func reportsLatestSessionUsageAsStatusContent() async throws {
        let sessionID = "status-session"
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
        _ = try await adapter.loadStatus()

        try client.receive(try Self.usageLine(sessionID: sessionID, used: 100, size: 800))
        try client.receive(try Self.usageLine(sessionID: sessionID, used: 200, size: 800))
        try client.receive(try Self.usageLine(sessionID: "other-session", used: 700, size: 800))

        let content = try await adapter.loadStatus()
        guard case .code(let text) = try #require(content.first) else {
            Issue.record("状態が整形済みテキスト(.code)として返らなかった")
            return
        }
        #expect(text.contains("75%"))
        #expect(text.contains("200"))
        #expect(text.contains("800"))
        #expect(!text.contains("700"))

        adapter.close()
        for await event in adapter.events {
            Issue.record("状態取得で想定外のイベントを受信した: \(event)")
        }
    }

    private static func usageLine(sessionID: String, used: Int, size: Int) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": [
                "sessionId": sessionID,
                "update": ["sessionUpdate": "usage_update", "used": used, "size": size],
            ],
        ])
    }
}

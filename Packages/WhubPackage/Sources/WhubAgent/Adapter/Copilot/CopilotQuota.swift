import Foundation

public struct CopilotQuota: Sendable {
    public let remainingPercent: Double
    public let resetsAt: Date?

    @MainActor
    public static func fetch(executable: String? = nil) async throws -> Self? {
        let client = CopilotClient(executable: executable, headless: true)
        defer { client.close() }
        try await client.start(directory: FileManager.default.homeDirectoryForCurrentUser)
        let result = try await client.request("account.getQuota", [:])
        return try parse(result)
    }

    static func parse(_ result: [String: Any]) throws -> Self? {
        guard let snapshots = result["quotaSnapshots"] as? [String: Any] else {
            throw AgentError(.adapterFailed, "Copilotの利用枠の応答形式が不正です。")
        }
        guard let snapshot = snapshots["premium_interactions"] else { return nil }
        guard let quota = snapshot as? [String: Any] else {
            throw AgentError(.adapterFailed, "Copilotの月間利用枠の応答形式が不正です。")
        }
        guard quota["tokenBasedBilling"] as? Bool == true,
              quota["isUnlimitedEntitlement"] as? Bool != true else { return nil }
        guard let remaining = (quota["remainingPercentage"] as? NSNumber)?.doubleValue, remaining.isFinite else {
            throw AgentError(.adapterFailed, "Copilotの月間AIクレジット残量率が不正です。")
        }
        return Self(remainingPercent: max(0, min(100, remaining)), resetsAt: AgentJSON.iso8601Date(quota["resetDate"]))
    }
}

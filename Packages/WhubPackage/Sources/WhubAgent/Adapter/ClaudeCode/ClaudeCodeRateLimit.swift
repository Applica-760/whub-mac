import Foundation

public struct ClaudeCodeRateLimit: Sendable {
    public let remainingPercent: Double
    public let resetsAt: Date?

    init?(_ value: Any?) {
        guard let window = value as? [String: Any],
              let used = window["utilization_precise"] as? NSNumber ?? window["utilization"] as? NSNumber,
              used.doubleValue.isFinite else { return nil }
        remainingPercent = max(0, min(100, 100 - used.doubleValue))
        resetsAt = (window["resets_at"] as? String).flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                ?? (try? Date.ISO8601FormatStyle().parse($0))
        }
    }

    @MainActor
    public static func fetch(executable: String? = nil) async throws -> (fiveHours: Self?, weekly: Self?) {
        let client = ClaudeCodeClient(executable: executable)
        defer { client.disconnect() }
        try await client.connect(directory: NSHomeDirectory())
        try Task.checkCancellation()

        let usage = try await client.request("get_usage")
        guard let limits = availableLimits(in: usage) else {
            throw AgentError(.adapterFailed, "Claude Codeの利用枠を取得できませんでした。")
        }
        let fiveHours = Self(limits["five_hour"])
        let weekly = Self(limits["seven_day"])
        guard fiveHours != nil || weekly != nil else {
            throw AgentError(.adapterFailed, "Claude Codeの全体の利用枠を取得できませんでした。")
        }
        return (fiveHours, weekly)
    }

    static func availableLimits(in usage: [String: Any]) -> [String: Any]? {
        guard usage["rate_limits_available"] as? Bool == true else { return nil }
        return usage["rate_limits"] as? [String: Any]
    }
}

import Foundation

public struct CodexRateLimit: Sendable {
    public let minutes: Int
    public let remainingPercent: Double
    public let resetsAt: Date?

    init?(_ value: Any?) {
        guard let window = value as? [String: Any],
              let used = (window["usedPercent"] as? NSNumber)?.doubleValue, used.isFinite,
              let minutes = window["windowDurationMins"] as? Int, minutes > 0 else { return nil }
        self.minutes = minutes
        remainingPercent = max(0, min(100, 100 - used))
        let timestamp = (window["resetsAt"] as? NSNumber)?.doubleValue
        resetsAt = timestamp.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
    }

    @MainActor
    public static func fetch(executable: String? = nil) async throws -> [Self] {
        let client = CodexClient(executable: executable)
        defer { client.disconnect() }
        try await client.connect(directory: NSHomeDirectory())
        try Task.checkCancellation()

        let result = try await client.request("account/rateLimits/read")
        let buckets = result["rateLimitsByLimitId"] as? [String: [String: Any]]
        let fallback = result["rateLimits"] as? [String: Any]
        let snapshot = buckets?["codex"] ?? fallback.flatMap { bucket in
            let id = bucket["limitId"] as? String
            return id == nil || id == "codex" ? bucket : nil
        }
        return ["primary", "secondary"].compactMap { Self(snapshot?[$0]) }
    }
}

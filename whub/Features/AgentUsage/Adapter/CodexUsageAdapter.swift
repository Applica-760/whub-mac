import Foundation
import WhubAgent

struct CodexUsageAdapter {
    var executable: String? = nil

    func fetch() async throws -> AgentUsage {
        let windows = try await CodexRateLimit.fetch(executable: executable)
        let periods: [(Int, UsageLimit.Period)] = [(300, .fiveHours), (10080, .weekly)]
        let limits = periods.compactMap { minutes, period -> UsageLimit? in
            guard let window = windows.first(where: { $0.minutes == minutes }) else { return nil }
            return UsageLimit(period: period, group: nil, remainingPercent: window.remainingPercent,
                              resetsAt: window.resetsAt, allowance: nil)
        }
        return AgentUsage(agent: .codex, updatedAt: Date(), limits: limits)
    }
}

import Foundation
import WhubAgent

struct AntigravityUsageAdapter {
    var executable: String? = nil

    func fetch() async throws -> AgentUsage {
        let windows = try await AntigravityQuota.fetch(executable: executable)
        let periods: [(AntigravityQuota.Window, UsageLimit.Period)] = [(.fiveHours, .fiveHours), (.weekly, .weekly)]
        let limits = periods.compactMap { window, period -> UsageLimit? in
            guard let quota = windows.first(where: { $0.window == window }) else { return nil }
            return UsageLimit(period: period, group: "Gemini Models", remainingPercent: quota.remainingPercent,
                              resetsAt: quota.resetsAt, allowance: nil)
        }
        return AgentUsage(agent: .antigravity, updatedAt: Date(), limits: limits)
    }
}
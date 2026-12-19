import Foundation
import WhubAgent

struct ClaudeCodeUsageAdapter {
    var executable: String? = nil

    func fetch() async throws -> AgentUsage {
        let windows = try await ClaudeCodeRateLimit.fetch(executable: executable)
        let periods: [(UsageLimit.Period, ClaudeCodeRateLimit?)] = [(.fiveHours, windows.fiveHours), (.weekly, windows.weekly)]
        let limits = periods.compactMap { period, window -> UsageLimit? in
            guard let window else { return nil }
            return UsageLimit(period: period, group: nil, remainingPercent: window.remainingPercent,
                              resetsAt: window.resetsAt, allowance: nil)
        }
        return AgentUsage(agent: .claudeCode, updatedAt: Date(), limits: limits)
    }
}
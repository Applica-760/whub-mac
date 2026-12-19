import Foundation
import WhubAgent

struct CopilotUsageAdapter {
    var executable: String? = nil

    func fetch() async throws -> AgentUsage {
        let quota = try await CopilotQuota.fetch(executable: executable)
        let limits = quota.map {
            [UsageLimit(period: .monthly, group: nil, remainingPercent: $0.remainingPercent,
                        resetsAt: $0.resetsAt, allowance: nil)]
        } ?? []
        return AgentUsage(agent: .copilot, updatedAt: Date(), limits: limits)
    }
}
import Foundation
import WhubAgent

struct AgentUsage: Equatable {
    let agent: AgentKind
    let updatedAt: Date
    let limits: [UsageLimit]
}

struct UsageLimit: Equatable {
    enum Period {
        case fiveHours, weekly, monthly
    }

    let period: Period
    let group: String?
    let remainingPercent: Double?
    let resetsAt: Date?
    let allowance: UsageAllowance?
}

struct UsageAllowance: Equatable {
    enum Unit {
        case aiCredits, requests
    }

    let unit: Unit
    let total: Double
    let used: Double
}

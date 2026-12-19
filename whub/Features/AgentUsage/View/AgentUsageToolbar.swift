import SwiftUI
import WhubAgent

struct AgentUsageToolbar: View {
    @ObservedObject var store = AgentUsageStore.shared

    var indicators: [AgentUsageIndicator] {
        store.agents.map { agent in
            AgentUsageIndicator(usage: store.usage(for: agent), agent: agent, isStale: store.isUsageStale(for: agent))
        }
    }

    var body: some View {
        let indicators = indicators
        HStack(spacing: 4) {
            ForEach(indicators, id: \.agent) { indicator in
                if indicator.agent != indicators.first?.agent {
                    Divider()
                        .frame(height: 16)
                        .accessibilityHidden(true)
                }
                indicator
            }
        }
        .onAppear { Task { await store.loadOnStartup() } }
    }
}

struct AgentUsageIndicator: View {
    let usage: AgentUsage?
    var agent: AgentKind = .codex
    var isStale = false

    var staleStatusLabel: String? {
        isStale ? "更新できなかったため、前回の残量を表示しています" : nil
    }

    var bars: [AgentUsageBar] {
        let tint: Color = switch agent {
        case .codex: .green
        case .claudeCode: .orange
        case .antigravity: .blue
        case .copilot: .purple
        }
        let periods: [(UsageLimit.Period, String, Color)] = agent == .copilot
            ? [(.monthly, "月", tint)]
            : [(.fiveHours, "5h", tint), (.weekly, "週", tint.opacity(0.55))]
        return periods.map { period, label, color in
            let remaining = usage?.limits.first { $0.period == period }?.remainingPercent
            return AgentUsageBar(label: label, remainingPercent: remaining, tint: color)
        }
    }

    var body: some View {
        ControlGroup {
            HStack(spacing: 8) {
                Image(agent.iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .accessibilityLabel(agent.displayName)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(bars, id: \.label) { bar in
                        bar
                    }
                }
                if let staleStatusLabel {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                        .accessibilityLabel(Text(staleStatusLabel))
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, 8)
        }
        .help(staleStatusLabel ?? "\(agent.displayName)の利用枠")
    }
}

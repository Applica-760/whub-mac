import SwiftUI
import WhubAgent

struct AgentUsageToolbar: View {
    @ObservedObject private var store = AgentUsageStore.shared

    var body: some View {
        AgentUsageIndicator(usage: store.codexUsage, isStale: store.isCodexUsageStale)
            .onAppear { Task { await store.loadOnStartup() } }
    }
}

struct AgentUsageIndicator: View {
    let usage: AgentUsage?
    var isStale = false

    var staleStatusLabel: String? {
        isStale ? "更新できなかったため、前回の残量を表示しています" : nil
    }

    var bars: [AgentUsageBar] {
        let periods: [(UsageLimit.Period, String, Color)] = [
            (.fiveHours, "5h", .green),
            (.weekly, "週", .green.opacity(0.55))
        ]
        return periods.map { period, label, color in
            let remaining = usage?.limits.first { $0.period == period }?.remainingPercent
            return AgentUsageBar(label: label, remainingPercent: remaining, tint: color)
        }
    }

    var body: some View {
        ControlGroup {
            HStack(spacing: 8) {
                Image(AgentKind.codex.iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .accessibilityLabel("Codex")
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
        .help(staleStatusLabel ?? "Codexの利用枠")
    }
}

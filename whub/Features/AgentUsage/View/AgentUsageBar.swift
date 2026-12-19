import SwiftUI

struct AgentUsageBar: View {
    let label: String
    let remainingPercent: Double?
    let tint: Color

    var valueLabel: String {
        remainingPercent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "—"
    }

    func filledWidth(_ width: CGFloat) -> CGFloat {
        width * CGFloat((remainingPercent ?? 0) / 100)
    }

    var body: some View {
        let trackWidth: CGFloat = 42
        HStack(spacing: 3) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 17, alignment: .leading)
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(tint)
                        .frame(width: filledWidth(trackWidth))
                }
                .frame(width: trackWidth, height: 4)
            Text(valueLabel)
                .monospacedDigit()
                .frame(width: 28, alignment: .trailing)
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }
}

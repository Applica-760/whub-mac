import SwiftUI

struct AgentUsageBar: View {
    let label: String
    let remainingPercent: Double?
    let tint: Color

    private static let percentFormat: FloatingPointFormatStyle<Double>.Percent = .percent.precision(.fractionLength(0))

    var valueLabel: String {
        remainingPercent.map { ($0 / 100).formatted(Self.percentFormat) } ?? "—"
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
            ZStack(alignment: .trailing) {
                Text(1.0, format: Self.percentFormat).hidden()
                Text(valueLabel)
            }
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }
}

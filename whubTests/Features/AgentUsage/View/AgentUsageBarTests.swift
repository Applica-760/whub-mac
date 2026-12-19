import CoreFoundation
import SwiftUI
import Testing
@testable import whub

// AU-F-019：同じ利用枠では残量率が高いほどバーが長くなる。
// AU-F-020：バーの色はCodexが緑、Claude Codeがオレンジ、Agyが青、Copilotが紫になる。
// AU-F-021：同じサービスの5時間枠と週間枠は、色の濃淡と配置で見分けられる。
// 未検証：AU-F-020・AU-F-021の実画面とCodex以外の表示。
// 実機確認：AU-F-020〜AU-F-021はライト・ダーク両方と起動中の切り替え時に視認性を確認する。
@Suite @MainActor
struct AgentUsageBarTests {
    @Test func remainingUsageSetsBarLength() {
        let short = AgentUsageBar(label: "5h", remainingPercent: 25, tint: .green)
        let long = AgentUsageBar(label: "週", remainingPercent: 60, tint: .green)
        #expect(short.filledWidth(20) == 5)
        #expect(long.filledWidth(20) == 12)
    }

    @Test func codexUsesGreenAndDifferentShadesForItsTwoPeriods() {
        let bars = AgentUsageIndicator(usage: nil).bars
        #expect(bars.map(\.tint) == [.green, .green.opacity(0.55)])
    }
}

import SwiftUI
import Testing
import WhubAgent
@testable import whub

// AU-F-016：Codex・Claude Code・Agyの各5時間枠と週間枠、Copilotの月間枠を同時に確認できる。
// AU-F-017：一度も取得できていない利用枠と、取得した残量が0%の利用枠を見分けられる。
// AU-F-018：更新に失敗すると、表示中の残量が前回取得した古い値だと分かる。
// AU-D-002：4サービスの利用枠を共通モデルと共通UIで表示し、ViewにCLI固有の取得・変換処理を置かない。
// 未作成：AU-D-002
// 未検証：AU-F-016の実際のToolbar表示。
// 設計レビュー：AU-D-002。
@Suite @MainActor
struct AgentUsageToolbarTests {
    @Test func codexLimitsAppearAfterStartup() async {
        let store = AgentUsageStore(fetchers: [
            .codex: { Self.usage(.codex, remaining: UsageCLITestData.remaining) }
        ])
        #expect(AgentUsageIndicator(usage: store.codexUsage).bars.map(\.remainingPercent) == [nil, nil])

        await store.loadOnStartup()

        let bars = AgentUsageIndicator(usage: store.codexUsage).bars
        #expect(bars.map(\.label) == ["5h", "週"])
        #expect(bars.map(\.remainingPercent) == UsageCLITestData.remaining)
    }

    @Test func comparesCodexAndClaudeCodeAfterStartup() async {
        let store = AgentUsageStore(fetchers: [
            .codex: { Self.usage(.codex, remaining: UsageCLITestData.remaining) },
            .claudeCode: { Self.usage(.claudeCode, remaining: UsageCLITestData.claudeRemaining) }
        ])
        await store.loadOnStartup()

        let codexBars = AgentUsageIndicator(usage: store.codexUsage, agent: .codex).bars
        let claudeBars = AgentUsageIndicator(usage: store.claudeCodeUsage, agent: .claudeCode).bars
        // AU-F-016 基準：両サービスの5時間枠・週間枠を取り違えず表示する。
        #expect(codexBars.map(\.label) == claudeBars.map(\.label))
        #expect(codexBars.map(\.remainingPercent) == UsageCLITestData.remaining)
        #expect(claudeBars.map(\.remainingPercent) == UsageCLITestData.claudeRemaining)
        // AU-F-020 基準：Claude Codeの5時間枠のバーはオレンジになる。
        #expect(claudeBars.first?.tint == .orange)
    }

    @Test func comparesAllServicesInToolbarOrderAfterStartup() async throws {
        try await withUsageCLI(codexUsageCLI()) { codex in
            try await withUsageCLI(claudeUsageCLI()) { claude in
                try await withUsageCLI(agyUsageCLI()) { agy in
                    try await withUsageCLI(copilotUsageCLI()) { copilot in
                        let store = AgentUsageStore(codex: CodexUsageAdapter(executable: codex),
                                                    claudeCode: ClaudeCodeUsageAdapter(executable: claude),
                                                    antigravity: AntigravityUsageAdapter(executable: agy),
                                                    copilot: CopilotUsageAdapter(executable: copilot))
                        await store.loadOnStartup()

                        let indicators = AgentUsageToolbar(store: store).indicators
                        // AU-F-016 基準：指定順に4サービスが並び、AgyはGeminiの2枠だけを表示する。
                        #expect(indicators.map(\.agent) == [.codex, .claudeCode, .antigravity, .copilot])
                        #expect(indicators.map { $0.bars.map(\.remainingPercent) } == [
                            UsageCLITestData.remaining, UsageCLITestData.claudeRemaining,
                            UsageCLITestData.agyRemaining, [UsageCLITestData.copilotRemaining]
                        ])
                        // AU-F-020 基準：Agyの5時間枠のバーは青になる。
                        let gemini = try #require(indicators.first { $0.agent == .antigravity })
                        #expect(gemini.bars.first?.tint == .blue)
                    }
                }
            }
        }
    }

    @Test(arguments: [true, false])
    func showsOnlyCopilotAICreditQuotaAfterStartup(tokenBasedBilling: Bool) async throws {
        let copilotLimits = tokenBasedBilling
            ? [UsageLimit(period: .monthly, group: nil, remainingPercent: UsageCLITestData.copilotRemaining,
                          resetsAt: Date(timeIntervalSince1970: UsageCLITestData.copilotReset), allowance: nil)]
            : []
        let store = AgentUsageStore(fetchers: [
            .codex: { Self.usage(.codex, remaining: UsageCLITestData.remaining) },
            .copilot: { AgentUsage(agent: .copilot, updatedAt: Date(), limits: copilotLimits) }
        ])
        await store.loadOnStartup()

        let codexBars = AgentUsageIndicator(usage: store.codexUsage, agent: .codex).bars
        let copilotBars = AgentUsageIndicator(usage: store.copilotUsage, agent: .copilot).bars
        // AU-F-016 基準：Codexの2枠とCopilotの月間枠1件を表示する。
        #expect(codexBars.map(\.remainingPercent) == UsageCLITestData.remaining)
        let monthly = try #require(copilotBars.first)
        #expect(copilotBars.count == 1)
        // AU-F-004 基準：旧リクエスト課金なら月間AIクレジット残量は未取得として表示する。
        #expect(monthly.remainingPercent == (tokenBasedBilling ? UsageCLITestData.copilotRemaining : nil))
        // AU-F-020 基準：Copilotの月間枠のバーは紫になる。
        #expect(monthly.tint == .purple)
    }

    @Test func distinguishesMissingUsageFromZeroRemaining() {
        let missing = AgentUsageBar(label: "5h", remainingPercent: nil, tint: .green)
        let empty = AgentUsageBar(label: "5h", remainingPercent: 0, tint: .green)
        #expect(missing.valueLabel == "—")
        #expect(empty.valueLabel == "0%")
    }

    @Test func staleUsageKeepsTheBarsAndExposesAStatusLabel() {
        let usage = Self.usage(.codex, remaining: UsageCLITestData.remaining)
        let fresh = AgentUsageIndicator(usage: usage)
        let stale = AgentUsageIndicator(usage: usage, isStale: true)

        // AU-F-018 基準：残量を表示し続け、古い値と分かるラベルを添える。
        #expect(stale.bars.map(\.remainingPercent) == UsageCLITestData.remaining)
        #expect(fresh.staleStatusLabel == nil)
        #expect(stale.staleStatusLabel?.isEmpty == false)
    }

    private static func usage(_ agent: AgentKind, remaining: [Double?]) -> AgentUsage {
        AgentUsage(agent: agent, updatedAt: Date(), limits: [
            UsageLimit(period: .fiveHours, group: nil, remainingPercent: remaining[0],
                       resetsAt: Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset), allowance: nil),
            UsageLimit(period: .weekly, group: nil, remainingPercent: remaining[1],
                       resetsAt: Date(timeIntervalSince1970: UsageCLITestData.weeklyReset), allowance: nil)
        ])
    }
}

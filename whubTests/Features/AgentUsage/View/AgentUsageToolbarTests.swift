import SwiftUI
import Testing
import WhubAgent
@testable import whub

// AU-F-016：Codex・Claude Code・Agyの各5時間枠と週間枠、Copilotの月間枠を同時に確認できる。
// AU-F-017：一度も取得できていない利用枠と、取得した残量が0%の利用枠を見分けられる。
// AU-F-018：更新に失敗すると、表示中の残量が前回取得した古い値だと分かる。
// AU-D-002：4サービスの利用枠を共通モデルと共通UIで表示し、ViewにCLI固有の取得・変換処理を置かない。
// 未作成：AU-D-002
// 未検証：AU-F-016のAgy・Copilotと実際のToolbar表示。
// 設計レビュー：AU-D-002。
@Suite @MainActor
struct AgentUsageToolbarTests {
    @Test func codexLimitsAppearAfterStartup() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let store = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            #expect(AgentUsageIndicator(usage: store.codexUsage).bars.map(\.remainingPercent) == [nil, nil])

            await store.loadOnStartup()

            let bars = AgentUsageIndicator(usage: store.codexUsage).bars
            #expect(bars.map(\.label) == ["5h", "週"])
            #expect(bars.map(\.remainingPercent) == UsageCLITestData.remaining)
        }
    }

    @Test func comparesCodexAndClaudeCodeAfterStartup() async throws {
        try await withUsageCLI(codexUsageCLI()) { codex in
            try await withUsageCLI(claudeUsageCLI()) { claude in
                let store = AgentUsageStore(codex: CodexUsageAdapter(executable: codex),
                                            claudeCode: ClaudeCodeUsageAdapter(executable: claude))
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
        }
    }

    @Test func distinguishesMissingUsageFromZeroRemaining() {
        let missing = AgentUsageBar(label: "5h", remainingPercent: nil, tint: .green)
        let empty = AgentUsageBar(label: "5h", remainingPercent: 0, tint: .green)
        #expect(missing.valueLabel == "—")
        #expect(empty.valueLabel == "0%")
    }

    @Test func staleUsageKeepsTheBarsAndExposesAStatusLabel() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = try await CodexUsageAdapter(executable: executable).fetch()
            let fresh = AgentUsageIndicator(usage: usage)
            let stale = AgentUsageIndicator(usage: usage, isStale: true)

            // AU-F-018 基準：残量を表示し続け、古い値と分かるラベルを添える。
            #expect(stale.bars.map(\.remainingPercent) == UsageCLITestData.remaining)
            #expect(fresh.staleStatusLabel == nil)
            #expect(stale.staleStatusLabel?.isEmpty == false)
        }
    }
}

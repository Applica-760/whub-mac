import Darwin
import Foundation
import Testing
@testable import WhubAgent
@testable import whub

// AU-F-005：同じ残量なら、使用率75%・残量比0.25・残量率25%のどの形式で報告されても、残量率は25%になる。
// AU-F-006：サービスから通知されたリセット時刻を、該当する利用枠の日時として取得できる。
// AU-D-001：各CLI固有の取得と変換をAdapterに集約し、WhubAgentの既存の通信・解析処理を活用する。
// 未作成：AU-D-001
// 設計レビュー：AU-D-001。
// 実機確認：AU-F-001〜AU-F-006は各CLIの実際の応答と照合する。Copilotの絶対量の単位は未確認。
@Suite @MainActor
struct AgentUsageAdapterTests {
    // AU-F-001：Codexの全体枠が単一枠と複数枠の両方に含まれても、5時間・週間の残量率をそれぞれ1件だけ取得できる。
    @Test func codexAccountLimits() async throws {
        let usage: AgentUsage = try await withUsageCLI(codexUsageCLI()) { executable in
            try await CodexUsageAdapter(executable: executable).fetch()
        }

        // AU-F-001 基準：Codex全体の5時間枠と週間枠が1件ずつあり、別枠は含まない。
        #expect(usage.agent == .codex)
        #expect(usage.limits.count == 2)
        let short = try #require(usage.limits.first { $0.period == .fiveHours })
        let weekly = try #require(usage.limits.first { $0.period == .weekly })

        // AU-F-005 基準：使用率75%と40%は、それぞれ残量25%と60%になる。
        #expect([short.remainingPercent, weekly.remainingPercent] == UsageCLITestData.remaining)

        // AU-F-006 基準：各枠のリセット時刻をUnix秒から復元する。
        #expect(short.resetsAt == Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset))
        #expect(weekly.resetsAt == Date(timeIntervalSince1970: UsageCLITestData.weeklyReset))
    }

    // AU-F-002：Claude Codeのモデル別枠や追加利用枠があっても、全体の5時間・週間の残量率を取得できる。
    @Test(arguments: [false, true])
    func claudeAccountLimits(fractionalSeconds: Bool) async throws {
        let usage: AgentUsage = try await withUsageCLI(claudeUsageCLI(fractionalSeconds: fractionalSeconds)) { executable in
            try await ClaudeCodeUsageAdapter(executable: executable).fetch()
        }

        // AU-F-002 基準：全体の5時間枠・週間枠を取得し、モデル別枠と追加利用枠を含めない。
        #expect(usage.agent == .claudeCode)
        #expect(usage.limits.map(\.period) == [.fiveHours, .weekly])
        // AU-F-005 基準：小数を含む使用率から残量率に変換する。
        #expect(usage.limits.map(\.remainingPercent) == UsageCLITestData.claudeRemaining)
        // AU-F-006 基準：小数秒の有無にかかわらず、各枠の日時を復元する。
        let resets = [UsageCLITestData.fiveHourReset, UsageCLITestData.weeklyReset]
        #expect(usage.limits.map(\.resetsAt) == resets.map { Date(timeIntervalSince1970: $0) })
    }

    // AU-F-003：AgyはGemini Modelsの5時間・週間の残量率だけを取得し、Claude and GPT modelsの値を含めない。
    @Test func agyGeminiQuota() async throws {
        let usage: AgentUsage = try await withUsageCLI(agyUsageCLI()) { executable in
            try await AntigravityUsageAdapter(executable: executable).fetch()
        }

        // AU-F-003 基準：別グループが先にあっても、Gemini Modelsの5時間枠・週間枠だけを取得する。
        #expect(usage.agent == .antigravity)
        #expect(usage.limits.count == 2)
        let short = try #require(usage.limits.first { $0.period == .fiveHours })
        let weekly = try #require(usage.limits.first { $0.period == .weekly })
        // AU-F-005 基準：残量比を0〜100の残量率に変換する。
        #expect([short.remainingPercent, weekly.remainingPercent] == UsageCLITestData.agyRemaining)
        // AU-F-006 基準：各枠のリセット時刻を復元する。
        #expect(short.resetsAt == Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset))
        #expect(weekly.resetsAt == Date(timeIntervalSince1970: UsageCLITestData.weeklyReset))
    }

    // AU-F-004：Copilotは月間AIクレジットの残量率を取得し、会話のコンテキスト残量や従来のリクエスト回数と混同しない。
    @Test func copilotMonthlyAICreditQuota() async throws {
        let usage: AgentUsage = try await withUsageCLI(copilotUsageCLI()) { executable in
            try await CopilotUsageAdapter(executable: executable).fetch()
        }

        // AU-F-004 基準：chat・completionsは対象外。絶対量は単位未確認のため扱わない。
        #expect(usage.agent == .copilot)
        #expect(usage.limits.map(\.period) == [.monthly])
        let monthly = try #require(usage.limits.first)
        #expect(monthly.allowance == nil)
        // AU-F-005 基準：件数から再計算せず、応答の残量率をそのまま取得する。
        #expect(monthly.remainingPercent == UsageCLITestData.copilotRemaining)
        // AU-F-006 基準：月間枠のリセット時刻を復元する。
        #expect(monthly.resetsAt == Date(timeIntervalSince1970: UsageCLITestData.copilotReset))
    }

    @Test func copilotIgnoresLegacyRequestBasedQuota() throws {
        let reset = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: UsageCLITestData.copilotReset))
        let legacy: [String: Any] = [
            "quotaSnapshots": [
                "premium_interactions": [
                    "hasQuota": true,
                    "isUnlimitedEntitlement": false,
                    "tokenBasedBilling": false,
                    "remainingPercentage": UsageCLITestData.copilotRemaining,
                    "resetDate": reset
                ]
            ]
        ]
        // AU-F-004 基準：旧リクエスト課金（tokenBasedBilling=false）なら月間AIクレジット残量は未取得とする。
        #expect(try CopilotQuota.parse(legacy) == nil)
    }

    // AU-N-003：取得の成否にかかわらず、取得用の子プロセスは終了する。
    @Test(arguments: [false, true])
    func usageProcessExitsAfterResponse(fails: Bool) async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let controls = UsageCLIControls(executable: executable)
            let adapter = CodexUsageAdapter(executable: executable)
            if fails {
                try controls.failNextRequest()
                await #expect(throws: (any Error).self) { try await adapter.fetch() }
            } else {
                _ = try await adapter.fetch()
            }
            let pids = controls.requestPIDs
            try #require(pids.count == 1)
            let pid = try #require(pids.first)
            #expect(await testEventually { kill(pid, 0) == -1 && errno == ESRCH })
        }
    }
}

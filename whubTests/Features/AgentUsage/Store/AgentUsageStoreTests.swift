import Foundation
import Testing
@testable import WhubAgent
@testable import whub

// AU-F-007：起動時は会話を送らなくても、このMacの4サービスの利用枠を順に取得する。
// AU-F-008：ローカル・リモートのどちらのAgentBookセッションでも、初回から応答が完了するたびに該当サービスだけを再取得する。
// AU-F-009：ローカル・リモートとも実行中の追送では取得せず、2回追送しても応答が1回完了したときの取得は1回だけになる。
// AU-F-010：ローカル・リモートのどちらでも会話を中断すると、実行が終了した時点で該当サービスだけを再取得する。
// AU-F-011：ローカル・リモートのどちらでも会話の実行が失敗で終わると、該当サービスだけを再取得する。
// AU-F-012：取得済みの枠のリセット時刻が来ると、次の会話を待たずに該当サービスだけを再取得する。
// AU-F-014：会話の終了もリセットもない間は、5分経過しただけでは再取得しない。
// AU-F-015：更新に失敗しても、該当サービスの前回の残量と最終取得日時を保持する。
// AU-F-024：リモートセッションの利用枠も、このMacのCLIだけで取得し、同じサービスのローカル会話と共通の残量を更新する。
// AU-N-001：利用枠を非同期で取得し、取得の応答待ちや失敗が進行中の会話を止めない。
// AU-N-002：1サービスの利用枠を取得できなくても、他のサービスの取得は継続する。
// AU-N-003：取得の成功・失敗にかかわらず、取得後にUsage専用のプロセスが常駐しない。
// 未作成：AU-F-007、AU-F-012、AU-F-014、AU-F-024、AU-N-002
// 未検証：AU-F-008〜AU-F-011のリモート経路とCodex以外。
// 実機確認：AU-F-024はリモートで応答が完了したときの取得先とToolbarの残量を確認する。
// 実機確認：AU-N-003は取得終了後のプロセスも確認する。
@Suite @MainActor
struct AgentUsageStoreTests {
    @Test(arguments: [WhubAgent.AgentExecutionStatus.completed, .interrupted, .failed])
    func refreshesCodexAfterLocalResponseEnds(status: WhubAgent.AgentExecutionStatus) async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let backend = TestAgentSession()
            let tab = AgentBookTabStore(kind: .codex, target: testAgentTarget(backend), usageStore: usage)
            defer { tab.disconnect() }
            let controls = UsageCLIControls(executable: executable)

            await tab.store.connect(directory: "/project")
            try #require(tab.store.isConnected)
            for expectedCount in 1...UsageCLITestData.turns {
                await tab.store.send([.text("Work")])
                try #require(tab.store.isBusy)
                for _ in 0..<UsageCLITestData.followUps {
                    #expect(await tab.store.sendAdditionalInput([.text("Follow-up")]))
                }
                // AU-F-009 基準：実行中の通常送信・追送では利用枠を取得しない。
                #expect(controls.requestPIDs.count == expectedCount - 1)
                let previous = usage.codexUsage
                switch status {
                case .completed: backend.emit(.completed)
                case .interrupted:
                    await tab.store.interrupt()
                    backend.emit(.interrupted)
                case .failed: backend.emit(.failed("fixture failure"))
                case .running: Issue.record("Expected a terminal state")
                }
                // AU-F-008・010・011 基準：各終了後に1回取得し、表示する残量が更新される。
                try #require(await testEventually { usage.codexUsage != previous })
                #expect(controls.requestPIDs.count == expectedCount)
                #expect(AgentUsageIndicator(usage: usage.codexUsage).bars.map(\.remainingPercent) == UsageCLITestData.remaining)
            }
        }
    }

    @Test func failedRefreshPreservesLastSuccessfulUsageAndMarksItStale() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let controls = UsageCLIControls(executable: executable)
            await usage.loadOnStartup()
            let initial = try #require(usage.codexUsage)
            #expect(!usage.isCodexUsageStale)

            try controls.failNextRequest()
            usage.refreshAfterResponse(from: .codex)

            // AU-F-015 基準：取得失敗が確定しても、残量と最終取得日時を保持する。
            try #require(await testEventually { usage.isCodexUsageStale })
            #expect(usage.codexUsage == initial)
        }
    }

    @Test func conversationContinuesWhileUsageIsPendingAndAfterItFails() async throws {
        try await withUsageCLI(codexUsageCLI()) { executable in
            let usage = AgentUsageStore(codex: CodexUsageAdapter(executable: executable))
            let controls = UsageCLIControls(executable: executable)
            let backend = TestAgentSession()
            let tab = AgentBookTabStore(kind: .codex, target: testAgentTarget(backend), usageStore: usage)
            defer { tab.disconnect() }
            await tab.store.connect(directory: "/project")
            try #require(tab.store.isConnected)

            await usage.loadOnStartup()
            try #require(usage.codexUsage != nil)
            let startupRequests = controls.requestPIDs.count
            try controls.holdNextRequest()
            defer { try? controls.releaseRequest() }
            try controls.failNextRequest()
            await tab.store.send([.text("First turn")])
            backend.emit(.completed)
            try #require(await testEventually { controls.requestPIDs.count > startupRequests })

            // AU-N-001 基準：取得が保留中でも会話を開始でき、失敗後に同じ会話を完了できる。
            await tab.store.send([.text("While usage waits")])
            try #require(tab.store.isBusy)
            try controls.releaseRequest()
            try #require(await testEventually { usage.isCodexUsageStale })
            #expect(tab.store.isBusy)
            backend.emit(.completed)
            try #require(await testEventually { tab.store.exchanges.last?.status == .completed })
            try #require(await testEventually { !usage.isCodexUsageStale })
        }
    }
}

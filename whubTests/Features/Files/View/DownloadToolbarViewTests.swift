import Foundation
import Testing
@testable import whub

@Suite
struct DownloadToolbarViewTests {
    private static let timeZone = TimeZone(secondsFromGMT: 9 * 3600) ?? .gmt
    private static let runningRecord = DownloadRecord(
        id: UUID(), projectName: "whub-mac", startedAt: makeTime(14, 30, 5),
        destinationURL: URL(fileURLWithPath: "/downloads/whub-mac/2026-12-16_14-30-05", isDirectory: true),
        status: .downloading, completedCount: 13, totalCount: 20, failures: []
    )
    private static let discoveringRecord = DownloadRecord(
        id: UUID(), projectName: "docs", startedAt: makeTime(14, 31, 0),
        destinationURL: URL(fileURLWithPath: "/downloads/docs/2026-12-16_14-31-00", isDirectory: true),
        status: .discovering, completedCount: 0, totalCount: nil, failures: []
    )
    private static let completedRecord = DownloadRecord(
        id: UUID(), projectName: "esn-lab", startedAt: makeTime(14, 25, 10),
        destinationURL: URL(fileURLWithPath: "/downloads/esn-lab/2026-12-16_14-25-10", isDirectory: true),
        status: .completed, completedCount: 8, totalCount: 8, failures: []
    )
    private static let failedRecord = DownloadRecord(
        id: UUID(), projectName: "research-hub", startedAt: makeTime(14, 20, 30),
        destinationURL: URL(fileURLWithPath: "/downloads/research-hub/2026-12-16_14-20-30", isDirectory: true),
        status: .completed, completedCount: 4, totalCount: 6,
        failures: [
            .init(id: UUID(), path: "reports/a.csv", reason: "接続が切断されました"),
            .init(id: UUID(), path: "figures/b.png", reason: "保存先に書き込めません")
        ]
    )
    private static let cancelledRecord = DownloadRecord(
        id: UUID(), projectName: "old", startedAt: makeTime(14, 20, 0),
        destinationURL: URL(fileURLWithPath: "/downloads/old/2026-12-16_14-20-00", isDirectory: true),
        status: .cancelled, completedCount: 2, totalCount: 5, failures: []
    )

    // DL-F-028：Downloadの実行ごとにProject名と実行時刻を1行の表示データとして生成する。
    // 未検証：ボタンクリックによるポップオーバー開閉と実画面描画（DownloadUITestsで検証）。
    @Test func formatsProjectNameAndTimePerDownload() {
        let first = DownloadRowPresentation(record: Self.runningRecord, timeZone: Self.timeZone)
        let second = DownloadRowPresentation(record: Self.completedRecord, timeZone: Self.timeZone)

        // DL-F-028 基準：実行ごとにProject名とHH:mm:ss形式の実行時刻を持つ。
        #expect(first.projectName == "whub-mac")
        #expect(first.timeText == "14:30:05")
        #expect(second.projectName == "esn-lab")
        #expect(second.timeText == "14:25:10")
    }

    // DL-F-029：一覧の各行で進捗率、完了数、総数、失敗件数を表す表示データを生成する。
    // 未検証：実画面での描画結果（DownloadUITests・画面確認で検証）。
    @Test func formatsProgressPercentCountsAndFailureCount() {
        let running = DownloadRowPresentation(record: Self.runningRecord, timeZone: Self.timeZone)
        let completed = DownloadRowPresentation(record: Self.completedRecord, timeZone: Self.timeZone)
        let failed = DownloadRowPresentation(record: Self.failedRecord, timeZone: Self.timeZone)

        // DL-F-029 基準：転送中は進捗率・件数・進捗バー値、完了は完了表示、失敗ありは失敗件数と件数を持つ。
        #expect(running.statusText == "65%")
        #expect(running.statusTone == .secondary)
        #expect(running.countText == "13 / 20 ファイル")
        #expect(running.progress == .determinate(0.65))

        #expect(completed.statusText == "完了")
        #expect(completed.statusTone == .secondary)
        #expect(completed.countText == "8 / 8 ファイル")
        #expect(completed.progress == .none)

        #expect(failed.statusText == "2件失敗")
        #expect(failed.statusTone == .error)
        #expect(failed.countText == "4 / 6 ファイル")
        #expect(failed.progress == .none)
    }

    // DL-F-029：フォルダ探索中など総数が不明な間は「探索中…」と不確定進捗にし、%を出さない。
    @Test func formatsDiscoveringWithoutPercentWhenTotalUnknown() {
        let discovering = DownloadRowPresentation(record: Self.discoveringRecord, timeZone: Self.timeZone)

        // DL-F-029 基準：総数不明時は「探索中…」と不確定進捗になり、件数や%を持たない。
        #expect(discovering.statusText == "探索中…")
        #expect(!discovering.statusText.contains("%"))
        #expect(discovering.countText == nil)
        #expect(discovering.progress == .indeterminate)
    }

    // DL-F-030：実行中のDownloadの行だけ停止可能にする。
    // 未検証：停止ボタンの操作、Workspace切り替え後の表示維持、実転送の停止（DownloadStoreTests・DownloadUITestsで検証）。
    @Test func allowsCancelOnlyForActiveDownloads() {
        let running = DownloadRowPresentation(record: Self.runningRecord, timeZone: Self.timeZone)
        let discovering = DownloadRowPresentation(record: Self.discoveringRecord, timeZone: Self.timeZone)
        let completed = DownloadRowPresentation(record: Self.completedRecord, timeZone: Self.timeZone)
        let cancelled = DownloadRowPresentation(record: Self.cancelledRecord, timeZone: Self.timeZone)

        // DL-F-030 基準：転送中・探索中の行だけcanCancelがtrueで、完了・停止済みの行はfalse。
        #expect(running.canCancel)
        #expect(discovering.canCancel)
        #expect(!completed.canCancel)
        #expect(!cancelled.canCancel)
    }

    // DL-F-031：完了した行だけ保存先をFinderで開く操作を有効にする。
    // 未検証：実クリックとFinderの起動（DownloadUITests・実画面で確認）。
    @Test func allowsRevealInFinderOnlyForCompletedRow() {
        let running = DownloadRowPresentation(record: Self.runningRecord, timeZone: Self.timeZone)
        let discovering = DownloadRowPresentation(record: Self.discoveringRecord, timeZone: Self.timeZone)
        let completed = DownloadRowPresentation(record: Self.completedRecord, timeZone: Self.timeZone)
        let cancelled = DownloadRowPresentation(record: Self.cancelledRecord, timeZone: Self.timeZone)

        // DL-F-031 基準：完了行だけcanRevealInFinderがtrueで保存先URLを保持し、未完了・停止済みはfalse。
        #expect(completed.canRevealInFinder)
        #expect(completed.destinationURL == Self.completedRecord.destinationURL)
        #expect(!running.canRevealInFinder)
        #expect(!discovering.canRevealInFinder)
        #expect(!cancelled.canRevealInFinder)
    }

    // DL-F-032：取得や保存に失敗した項目と理由を表示データに保持する。
    // 未検証：実画面での表示と、再試行ボタン非表示（DL-F-033）のUI検証（DownloadUITestsで検証）。
    @Test func preservesFailedItemsAndReasons() {
        let failed = DownloadRowPresentation(record: Self.failedRecord, timeZone: Self.timeZone)

        // DL-F-032 基準：失敗した各項目名と失敗理由が順序どおり保持される。
        #expect(failed.failures.map(\.path) == ["reports/a.csv", "figures/b.png"])
        #expect(failed.failures.map(\.reason) == ["接続が切断されました", "保存先に書き込めません"])
    }

    private static func makeTime(_ hour: Int, _ minute: Int, _ second: Int) -> Date {
        let components = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: timeZone,
                                        year: 2026, month: 12, day: 16, hour: hour, minute: minute, second: second)
        return components.date ?? Date(timeIntervalSince1970: 0)
    }
}

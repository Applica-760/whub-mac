import AppKit
import Foundation
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct DownloadToolbarViewTests {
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

    // DL-F-028：ボタンをクリックすると一覧が開き、Downloadの実行ごとにProject名と実行時刻を1行に表示する。
    // 未検証：ボタンクリックによる実ポップオーバー開閉（DownloadUITestsで検証）。
    @Test func showsProjectNameAndTimePerDownload() throws {
        let host = hostView(DownloadListView(records: [Self.runningRecord, Self.completedRecord]))
        defer { withExtendedLifetime(host) {} }

        // DL-F-028 基準：実行ごとにProject名とHH:mm:ss形式の実行時刻が表示される。
        let texts = renderedTexts(in: host)
        #expect(texts.contains("whub-mac"))
        #expect(texts.contains("14:30:05"))
        #expect(texts.contains("esn-lab"))
        #expect(texts.contains("14:25:10"))
    }

    // DL-F-029：一覧の各行で進捗率、完了数、総数、失敗件数を確認できる。
    @Test func showsProgressPercentCountsAndFailureCount() throws {
        let host = hostView(DownloadListView(
            records: [Self.runningRecord, Self.completedRecord, Self.failedRecord]
        ))
        defer { withExtendedLifetime(host) {} }

        // DL-F-029 基準：転送中は進捗率と完了数/総数、完了は完了表示、失敗ありは失敗件数と完了数/総数を表示する。
        let texts = renderedTexts(in: host)
        #expect(texts.contains("65%"))
        #expect(texts.contains("13 / 20 ファイル"))
        #expect(texts.contains("完了"))
        #expect(texts.contains("8 / 8 ファイル"))
        #expect(texts.contains("2件失敗"))
        #expect(texts.contains("4 / 6 ファイル"))
    }

    // DL-F-029：フォルダ探索中など総数が不明な間は「探索中…」を表示し、進捗率（%）を出さない。
    @Test func showsDiscoveringWithoutPercentWhenTotalUnknown() throws {
        let host = hostView(DownloadListView(records: [Self.discoveringRecord]))
        defer { withExtendedLifetime(host) {} }

        // DL-F-029 基準：総数不明時は「探索中…」を表示し、%表記のテキストを含めない。
        let texts = renderedTexts(in: host)
        #expect(texts.contains("探索中…"))
        #expect(texts.allSatisfy { !$0.contains("%") })
    }

    // DL-F-030：実行中のDownloadの行から一括停止を依頼できる。
    // 未検証：Workspace切り替え後の表示維持と、実転送の停止（DownloadStoreTests・DownloadUITestsで検証）。
    @Test func offersCancelOnlyForActiveDownloads() throws {
        var cancelledIDs: [UUID] = []
        let host = hostView(DownloadListView(
            records: [Self.runningRecord, Self.discoveringRecord, Self.completedRecord, Self.cancelledRecord],
            onCancel: { cancelledIDs.append($0) }
        ))
        defer { withExtendedLifetime(host) {} }

        // DL-F-030 基準：実行中2行にだけ停止ボタンがあり、押した行のIDが通知される。
        let cancelButtons = accessibilityButtons(in: host).filter {
            ($0.accessibilityIdentifier() ?? "").hasPrefix("downloads.row.cancel.")
        }
        #expect(cancelButtons.count == 2)
        let runningCancel = try #require(cancelButtons.first {
            $0.accessibilityIdentifier() == "downloads.row.cancel.\(Self.runningRecord.id.uuidString)"
        })
        #expect(runningCancel.accessibilityPerformPress())
        #expect(cancelledIDs == [Self.runningRecord.id])
    }

    // DL-F-031：完了した行をクリックすると、そのDownloadの保存先をFinderで開く操作へ渡す。
    // 未検証：Finderの実起動（DownloadUITestsまたは実画面で確認）。
    @Test func revealsDestinationInFinderOnlyForCompletedRow() throws {
        var revealedURLs: [URL] = []
        let host = hostView(DownloadListView(
            records: [Self.runningRecord, Self.completedRecord],
            onRevealInFinder: { revealedURLs.append($0) }
        ))
        defer { withExtendedLifetime(host) {} }

        // DL-F-031 基準：完了した行だけクリックで保存先URLを通知し、転送中の行は通知しない。
        let revealButtons = accessibilityButtons(in: host).filter {
            ($0.accessibilityIdentifier() ?? "").hasPrefix("downloads.row.reveal.")
        }
        #expect(revealButtons.count == 1)
        let completedRow = try #require(revealButtons.first {
            $0.accessibilityIdentifier() == "downloads.row.reveal.\(Self.completedRecord.id.uuidString)"
        })
        #expect(completedRow.accessibilityPerformPress())
        #expect(revealedURLs == [Self.completedRecord.destinationURL])
    }

    // DL-F-032：取得や保存に失敗した項目と理由を確認できる。
    // DL-F-033：失敗した履歴には再試行の操作を表示しない。
    @Test func showsFailedItemsAndReasonsWithoutRetryAction() throws {
        let host = hostView(DownloadListView(records: [Self.failedRecord]))
        defer { withExtendedLifetime(host) {} }

        // DL-F-032 基準：失敗した各項目名と失敗理由が表示される。
        let texts = renderedTexts(in: host)
        #expect(texts.contains("reports/a.csv"))
        #expect(texts.contains("接続が切断されました"))
        #expect(texts.contains("figures/b.png"))
        #expect(texts.contains("保存先に書き込めません"))

        // DL-F-033 基準：再試行を表す操作やラベルを表示しない。
        let buttons = accessibilityButtons(in: host)
        #expect(buttons.allSatisfy { !containsRetryLabel($0) })
        #expect(texts.allSatisfy { !$0.localizedCaseInsensitiveContains("retry") && !$0.contains("再試行") })
    }

    private static func makeTime(_ hour: Int, _ minute: Int, _ second: Int) -> Date {
        let components = DateComponents(calendar: Calendar.current, timeZone: TimeZone.current,
                                        year: 2026, month: 12, day: 16, hour: hour, minute: minute, second: second)
        return components.date ?? Date(timeIntervalSince1970: 0)
    }

    private func hostView<Content: View>(_ view: Content) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 480)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func renderedTexts(in view: NSView) -> Set<String> {
        var texts = Set<String>()
        for element in accessibilityElements(in: view) {
            if let value = element.accessibilityValue() as? String, !value.isEmpty { texts.insert(value) }
            if let label = element.accessibilityLabel(), !label.isEmpty { texts.insert(label) }
            if let title = element.accessibilityTitle(), !title.isEmpty { texts.insert(title) }
        }
        return texts
    }

    private func accessibilityButtons(in view: NSView) -> [any NSAccessibilityProtocol] {
        accessibilityElements(in: view).filter { $0.accessibilityRole() == .button }
    }

    private func accessibilityElements(in view: NSView) -> [any NSAccessibilityProtocol] {
        var elements: [any NSAccessibilityProtocol] = []
        var visited = Set<ObjectIdentifier>()
        func collect(_ object: AnyObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let accessibility = object as? any NSAccessibilityProtocol {
                elements.append(accessibility)
                for child in accessibility.accessibilityChildren() ?? [] {
                    collect(child as AnyObject)
                }
            }
            if let nsView = object as? NSView {
                for subview in nsView.subviews { collect(subview) }
            }
        }
        collect(view)
        return elements
    }

    private func containsRetryLabel(_ element: any NSAccessibilityProtocol) -> Bool {
        let values = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityIdentifier()]
        return values.compactMap { $0 }.contains {
            $0.localizedCaseInsensitiveContains("retry") || $0.contains("再試行")
        }
    }
}

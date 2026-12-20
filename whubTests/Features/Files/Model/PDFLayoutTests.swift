import CoreGraphics
import Testing
@testable import whub

// PDF-F-025：表示領域の中央がページ間または見開きの組の間の余白にあるときは、直前のページまたは組を現在位置とする。
// 未作成：PDF-F-025の見開き範囲。
@Suite
struct PDFLayoutTests {
    @Test func pageOnlyScalesDownToFit() {
        let slide = CGSize(width: 720, height: 405)

        #expect(PDFLayout.pageSize(original: slide, availableWidth: 1000) == slide)
        #expect(PDFLayout.pageSize(original: slide, availableWidth: 480) == CGSize(width: 480, height: 270))
    }

    // PDF-F-007・014：レイアウトを切り替えても、ページ内の同じ箇所をできるだけ画面中央に残す。
    @Test func readingAnchorKeepsSameSpotWhenPageMovesAndResizes() {
        let singlePage = CGRect(x: 0, y: 1200, width: 720, height: 600)
        let anchor = PDFLayout.ReadingAnchor(page: 4, verticalCenter: 1650, pageFrame: singlePage)
        let spreadPage = CGRect(x: 370, y: 600, width: 360, height: 300)

        #expect(anchor.scrollOffset(in: spreadPage, viewportHeight: 400) == 625)
        #expect(anchor.scrollOffset(in: singlePage, viewportHeight: 400) == 1450)
    }

    @Test func readingAnchorDoesNotScrollBeforeDocumentStart() {
        let page = CGRect(x: 0, y: 8, width: 360, height: 300)
        let anchor = PDFLayout.ReadingAnchor(page: 1, verticalCenter: 58, pageFrame: page)

        #expect(anchor.scrollOffset(in: page, viewportHeight: 400) == 0)
    }

    @Test func centerInPageGapUsesPreviousPage() {
        let layout = PDFLayout(pageFrames: [
            CGRect(x: 0, y: 0, width: 200, height: 300),
            CGRect(x: 0, y: 320, width: 200, height: 300),
            CGRect(x: 0, y: 640, width: 200, height: 300),
        ])

        // PDF-F-025 基準：2ページ目と3ページ目の間では2ページ目が現在位置になる。
        #expect(layout.pageNumber(atVerticalCenter: 630) == 2)
    }

    // PDF-F-006：表紙なしの見開きは先頭から2枚ずつ並び、奇数の末尾は単独になる。
    @Test(arguments: [
        (pageCount: 5, expected: [[1, 2], [3, 4], [5]]),
        (pageCount: 6, expected: [[1, 2], [3, 4], [5, 6]]),
    ])
    func spreadsWithoutCoverStartWithFirstTwoPages(example: (pageCount: Int, expected: [[Int]])) {
        // PDF-F-006 基準：組は上から、組内のページは左から順に並ぶ。
        #expect(PDFLayout.spreads(pageCount: example.pageCount, showsCover: false) == example.expected)
    }

    // PDF-F-007：表紙ありの見開きは1ページ目を単独にし、2ページ目から組を作る。
    // 未検証：表紙設定を操作して切り替え、表紙なしに戻る画面経路。
    @Test(arguments: [
        (pageCount: 5, expected: [[1], [2, 3], [4, 5]]),
        (pageCount: 6, expected: [[1], [2, 3], [4, 5], [6]]),
    ])
    func spreadsWithCoverKeepFirstPageOnItsOwn(example: (pageCount: Int, expected: [[Int]])) {
        // PDF-F-007 基準：1ページ目が単独で、その後のページが順番に組になる。
        #expect(PDFLayout.spreads(pageCount: example.pageCount, showsCover: true) == example.expected)
    }
}

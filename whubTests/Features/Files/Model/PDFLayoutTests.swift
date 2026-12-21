import CoreGraphics
import Foundation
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

    @Test func drawingTransformEnlargesPDFInkBeyondItsNativeSize() throws {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 200, height: 100)
        let consumer = try #require(CGDataConsumer(data: data))
        let writer = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        writer.beginPDFPage(nil)
        writer.setFillColor(gray: 0, alpha: 1)
        writer.fill(CGRect(x: 20, y: 40, width: 20, height: 20))
        writer.endPDFPage()
        writer.closePDF()

        let provider = try #require(CGDataProvider(data: data))
        let document = try #require(CGPDFDocument(provider))
        let page = try #require(document.page(at: 1))
        let size = CGSize(width: 400, height: 200)
        let bitmap = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(origin: .zero, size: size))
        bitmap.concatenate(try #require(PDFLayout.drawingTransform(for: page, in: size)))
        bitmap.drawPDFPage(page)

        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        let midline = 100 * bitmap.bytesPerRow
        #expect(pixels[midline + 60] == 0)
        #expect(pixels[midline + 30] == 255)
        #expect(pixels[midline + 90] == 255)
    }

    @Test func fitUsesTheHeightForAPortraitPage() {
        let page = CGSize(width: 300, height: 600)
        let viewport = CGSize(width: 500, height: 300)

        #expect(PDFLayout.fittingScale(for: [page], in: viewport, spacing: 8) == 0.5)
    }

    @Test func fitReservesTheGapBetweenFacingPages() {
        let pages = [CGSize(width: 180, height: 240), CGSize(width: 220, height: 300)]
        let viewport = CGSize(width: 208, height: 500)

        #expect(PDFLayout.fittingScale(for: pages, in: viewport, spacing: 8) == 0.5)
    }

    @Test func zoomMaintainsTheSamePointAtTheViewportCenter() {
        let original = CGRect(x: 0, y: 100, width: 300, height: 200)
        let enlarged = CGRect(x: 0, y: 200, width: 600, height: 400)
        let anchor = PDFLayout.ZoomAnchor(page: 2, verticalCenter: 150, rowFrame: original)

        #expect(anchor.scrollOffset(in: enlarged, viewportHeight: 100, maximumOffset: 700) == 250)
        #expect(anchor.scrollOffset(in: original, viewportHeight: 100, maximumOffset: 350) == 100)
    }

    @Test func zoomKeepsTheGapAtTheCenterUnlessTheDocumentEnds() {
        let original = CGRect(x: 0, y: 100, width: 300, height: 200)
        let enlarged = CGRect(x: 0, y: 200, width: 600, height: 400)
        let anchor = PDFLayout.ZoomAnchor(page: 2, verticalCenter: 304, rowFrame: original)

        #expect(anchor.scrollOffset(in: enlarged, viewportHeight: 100, maximumOffset: 700) == 554)
        #expect(anchor.scrollOffset(in: enlarged, viewportHeight: 100, maximumOffset: 500) == 500)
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

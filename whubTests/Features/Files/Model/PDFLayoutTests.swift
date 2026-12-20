import CoreGraphics
import Testing
@testable import whub

// PDF-F-025：表示領域の中央がページ間または見開きの組の間の余白にあるときは、直前のページまたは組を現在位置とする。
// 未作成：PDF-F-025の見開き範囲。
@Suite
struct PDFLayoutTests {
    @Test func centerInPageGapUsesPreviousPage() {
        let layout = PDFLayout(pageFrames: [
            CGRect(x: 0, y: 0, width: 200, height: 300),
            CGRect(x: 0, y: 320, width: 200, height: 300),
            CGRect(x: 0, y: 640, width: 200, height: 300),
        ])

        // PDF-F-025 基準：2ページ目と3ページ目の間では2ページ目が現在位置になる。
        #expect(layout.pageNumber(atVerticalCenter: 630) == 2)
    }
}

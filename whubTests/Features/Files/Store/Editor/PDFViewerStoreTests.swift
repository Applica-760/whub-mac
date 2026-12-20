import Testing
@testable import whub

// PDF-F-026：先頭で←を押しても、末尾で→を押しても、表示位置は変わらない。
// PDF-F-027：別のタブから戻ると表紙設定と表示モードが保たれ、タブを閉じて同じPDFを開き直すと表紙なし・自動に戻る。
// 未作成：PDF-F-026の見開き範囲、PDF-F-027
@Suite @MainActor
struct PDFViewerStoreTests {
    @Test(arguments: [(page: 1, offset: -1), (page: 3, offset: 1)])
    func outwardArrowAtDocumentEndHasNoScrollDestination(boundary: (page: Int, offset: Int)) {
        let store = PDFViewerStore(pageCount: 3)
        store.updateCurrentPage(boundary.page)

        // PDF-F-026 基準：文書の端より外に進む操作ではスクロール先が発生しない。
        #expect(store.pageToMove(by: boundary.offset) == nil)
    }
}

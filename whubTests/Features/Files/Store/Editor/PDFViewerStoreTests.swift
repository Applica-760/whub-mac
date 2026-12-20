import Testing

// PDF-F-026：先頭で←を押しても、末尾で→を押しても、表示位置は変わらない。
// PDF-F-027：別のタブから戻ると表紙設定と表示モードが保たれ、タブを閉じて同じPDFを開き直すと表紙なし・自動に戻る。
// 未作成：PDF-F-026〜PDF-F-027
@Suite @MainActor
struct PDFViewerStoreTests {}

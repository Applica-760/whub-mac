import Testing

// PDF-F-017：倍率を変更できる範囲で、＋を押すと拡大し、−を押すと縮小する。
// PDF-F-018：拡大後に全体表示を選ぶと、単ページではページ全体、見開きでは表示中の組全体が表示領域に収まる。
// 未作成：PDF-F-017〜PDF-F-018
// 実機確認：倍率ボタンの操作と、全体表示に戻したときのページの収まり。
@Suite @MainActor
struct PDFToolbarViewTests {}

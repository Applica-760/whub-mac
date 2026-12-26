import Testing
@testable import whub

// DIFF-F-011：EditorViewでCmd+Dを実行すると、タブを増やさず本文表示が通常ビューと差分ビューで切り替わり、通常表示へ戻したときにカーソル位置・スクロール位置・入力フォーカスを復元する。
// DIFF-F-012：タブの右クリックメニューは、通常表示中なら「View Diffs」、差分表示中なら「Hide Diffs」を表示し、実行で同一タブの通常表示と差分表示を切り替える。
// DIFF-F-013：Diff Explorerの選択行は選択中タブが差分表示中のときのみ該当ファイルと同期し、通常Explorerツリーの選択は表示モードにかかわらず選択中タブのファイルと同期する。
// 未作成：DIFF-F-011〜DIFF-F-013
// 実機確認：DIFF-F-011（アプリ全体のメニューバー接続からのCmd+D操作）
@Suite @MainActor
struct EditorDiffViewTests {}

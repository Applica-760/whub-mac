import Testing

// APPR-F-005：Whub アクティブかつ右ペイン表示中に未処理の承認・質問要求があるとき、該当する AgentBookTabButton タブ番号に紐づく吹き出しへ AgentBookResponseView を自動表示し、表示時にフォーカスを奪わず送信元タブを識別して応答できる。
// APPR-F-006：選択中タブの最新ページに本文上の承認・質問カードが表示されている間は、同じ要求に対する吹き出しを重複表示しない。
// APPR-N-001：AgentBookTabButton に紐づく吹き出しは、AgentBookInputView（入力欄）と重なって文字入力を妨げない位置に配置される。
// APPR-F-007：別アプリ操作中または Whub の右ペイン非表示中に未処理の承認・質問要求があるとき、表示時にフォーカスを奪わない浮動 NSPanel（入力欄クリック時のみキー入力受付）を画面隅に自動表示し、共通の AgentBookResponseView で応答できる。
// APPR-F-008：Whub アクティブかつ右ペイン非表示中の浮動パネル表示時はアプリ内ショートカット（⇧⌘↩・⇧⌘⌫）でも応答でき、別アプリ操作中はシステムワイドのキー横取りを行わず UI 操作のみで応答する。
// 未作成：APPR-F-005〜APPR-F-008、APPR-N-001
// 実機確認：吹き出しと入力欄の非重複配置（APPR-N-001）、Safari 等別アプリ操作中および右ペイン非表示中の浮動パネル表示・フォーカス非奪取・入力欄クリック時の文字入力（APPR-F-007〜APPR-F-008）。
@Suite(.serialized) @MainActor
struct AgentBookRequestOverlayTests {}

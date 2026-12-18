import Testing

// AU-F-016：Codex・Claude Code・Agyの各5時間枠と週間枠、Copilotの月間枠を同時に確認できる。
// AU-F-017：一度も取得できていない利用枠と、取得した残量が0%の利用枠を見分けられる。
// AU-F-018：更新に失敗すると、表示中の残量が前回取得した古い値だと分かる。
// AU-D-002：4サービスの利用枠を共通モデルと共通UIで表示し、ViewにCLI固有の取得・変換処理を置かない。
// 未作成：AU-F-016〜AU-F-018、AU-D-002
// 設計レビュー：AU-D-002。
@Suite
struct AgentUsageToolbarTests {}

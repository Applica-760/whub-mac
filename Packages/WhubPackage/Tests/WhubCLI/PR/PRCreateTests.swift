import Testing

// エラー時は理由を標準エラーに出して `exit 1`。
// PR-F-001：`whub pr create "Project名" "Issue番号"` で PR の作成を開始できる。
// PR-F-002：Whub に未登録の Project 名なら、push 前にエラー。
// PR-F-003：Project の GitURL から指定の Issue を確認できなければ、push 前にエラー。
// PR-F-004：対象の worktree に未コミットの変更や未追跡ファイルがあれば、push 前にエラー。
// PR-F-005：ローカル `main` のコミットが `origin/main` に未反映なら、Issue ブランチの push 前にエラー。
// - 前提：親リポジトリで `git fetch origin` を実行した後、`origin/main` に含まれないコミットがローカル `main` にある。
// PR-F-006：作成前の確認を通過したら、対象の worktree から `issue/ISSUE` を push する。
// PR-F-007：push に成功したら、`issue/ISSUE` から `main` への PR を作成する。
// PR-F-008：同じブランチから `main` へのオープン中の PR があれば、その PR を更新する。
// PR-F-009：公開済みの `main` が Issue ブランチより先に進んでいても、PR を作成できる。
// PR-F-010：マージコンフリクトの警告（`warning:`）を標準エラーに、PR の URL を標準出力に出して `exit 0`。
// - 前提：PR 作成直後に取得した GitHub の `mergeable` が `CONFLICTING` である。
// PR-F-011：CI が実行中でも、PR の URL を返して終了する。
// 未作成：PR-F-001〜PR-F-011
@Suite struct PRCreateTests {}

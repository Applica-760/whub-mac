import Testing

// エラー時は理由を標準エラーに出して `exit 1`。
// WT-F-010：`whub wt rm "Project名" "Issue番号"` で対象の worktree を削除できる。
// WT-F-011：Whub に未登録の Project 名なら、削除前にエラー。
// WT-F-012：Project の GitURL から指定の Issue を確認できなければ、削除前にエラー。
// WT-F-013：親リポジトリの worktree 登録に対象のパスと `issue/ISSUE` の組み合わせがなければ、削除前にエラー。
// WT-F-014：対象の PR が GitHub 上で `MERGED` になったことを確認できなければ、削除前にエラー。
// WT-F-015：親リポジトリの `main` と `origin/main` が一致しなければ、削除前にエラー。
// WT-F-016：対象の worktree に未コミットの変更や未追跡ファイルがあれば、削除前にエラー。
// WT-F-017：`issue/ISSUE` の先端が `main` に取り込まれていなければ、削除前にエラー。
// - 操作：`git merge-base --is-ancestor issue/ISSUE main` で確認する。
// WT-F-018：確認を通過した worktree を、強制オプションなしで削除する。
// - 操作：親リポジトリで `git worktree remove ../../worktrees/PROJECT-ISSUE` を実行する。
// WT-F-019：削除後もディレクトリまたは `git worktree list` の登録が残っていれば、エラー。
// WT-F-020：worktree を削除しても、ローカルとリモートの `issue/ISSUE` ブランチを保持する。
// 未作成：WT-F-010〜WT-F-020
@Suite struct WorktreeRemoveTests {}

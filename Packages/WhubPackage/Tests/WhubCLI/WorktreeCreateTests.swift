import Testing

// エラー時は理由を標準エラーに出して `exit 1`。
// WT-F-001：`whub wt create "Project名" "Issue番号"` で worktree を作成できる。
// WT-F-002：Whub に未登録の Project 名なら、作成前にエラー。
// WT-F-003：Project の GitURL から指定の Issue を確認できなければ、作成前にエラー。
// WT-F-004：`git fetch origin` 後に `main` と `origin/main` が一致しなければ、作成前にエラー。
// WT-F-005：`main` と `origin/main` が一致したら、`main` から規約どおりのパスとブランチで worktree を作成する。
// - 操作：`git worktree add -b issue/ISSUE ../../worktrees/PROJECT-ISSUE main`
// WT-F-006：worktree 作成後、最初の push 前に `gh issue develop` で Issue に紐づくリモートブランチを作る。
// WT-F-007：`gh issue develop ISSUE --list` で、対象リポジトリの `issue/ISSUE` と Issue の紐づけを確認する。
// WT-F-008：紐づけを確認できたら、作成した worktree から `git push -u origin issue/ISSUE` を実行する。
// WT-F-009：push 後に、追跡先が `origin/issue/ISSUE` で、未送信コミットを示す `ahead` がないことを確認する。
// 未作成：WT-F-001〜WT-F-009
@Suite struct WorktreeCreateTests {}

import Testing

// エラー時は理由を標準エラーに出して `exit 1`。
// PR-F-012：`whub pr merge "Project名" "Issue番号"` で、指定した Issue の PR をマージできる。
// - 前提：利用者が差分と必要な検証結果を確認し、取り込みを指示している。
// PR-F-013：Whub に未登録の Project 名なら、マージ前にエラー。
// PR-F-014：Project の GitURL から指定の Issue を確認できなければ、マージ前にエラー。
// PR-F-015：対象リポジトリで `issue/ISSUE` から `main` へのオープン中の PR を特定できなければ、マージ前にエラー。
// PR-F-016：マージ直前の `mergeable` が `MERGEABLE` 以外なら、その判定を示してエラー。
// PR-F-017：必須のレビュー承認や最新の `main` への追従が済んでいなければ、不足している条件を示してエラー。
// PR-F-018：必須 CI チェックが実行中または未通過なら、その状態を示し、待機せずエラー。
// PR-F-019：`Closes #ISSUE` を記載した PR の `closingIssuesReferences` に対象 Issue がなければ、マージ前にエラー。
// PR-F-020：`Refs #ISSUE` を記載した PR の `closingIssuesReferences` に対象 Issue があれば、マージ前にエラー。
// PR-F-021：事前確認を通過した PR を、確認した先端コミットを指定してマージする。
// - 操作：`gh pr merge <PR番号> --merge --match-head-commit <確認したheadRefOid>`
// PR-F-022：マージ実行後に PR が `MERGED` になったことを確認できなければ、その状態を示してエラー。
// PR-F-023：`Closes #ISSUE` で取り込んだ場合は、対象 Issue が `CLOSED` になり、Issue のタイムラインにマージした PR が表示されることを確認する。
// PR-F-024：`Refs #ISSUE` で取り込んだ場合は、対象 Issue が `OPEN` のままであることを確認する。
// PR-F-025：マージに失敗したら、worktree とブランチを保持してエラー。
// 未作成：PR-F-012〜PR-F-025
@Suite struct PRMergeTests {}

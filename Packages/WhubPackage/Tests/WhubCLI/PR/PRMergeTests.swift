import Foundation
import Testing
@testable import WhubCLI

// エラー時は理由を標準エラーに出して `exit 1`、引数過不足時は `usage` を標準エラーに出して `exit 2`（CLI入口の結合テストは WhubCLIIntegrationTests）。
// PR-F-012：`whub pr merge "Project名" "Issue番号"` で、指定した Issue の PR マージから親リポジトリの `main` 同期まで完了できる（成功時は標準出力なしで `exit 0`）。
// 未検証：標準出力なしと `exit 0`・引数過不足時の `exit 2`（WhubCLIIntegrationTests で検証）。
// PR-F-013：Whub に未登録の Project 名なら、マージ前にエラー。
// PR-F-029：Issue 番号が不正、または対象 Project の登録情報（`gitURL` 未設定・非ローカル Host のみ）が実行条件を満たさなければ、マージ前にエラー（LocalHost と RemoteHost に同名がある場合は LocalHost を対象とする）。
// PR-F-014：Project の GitURL から指定の Issue を確認できなければ、マージ前にエラー。
// PR-F-030：対象の worktree が存在しない、現在ブランチが `issue/ISSUE` でない、または未コミットの変更・未追跡ファイルがあれば、マージ前にエラー。
// PR-F-031：親リポジトリが `main` ブランチでない、未コミットの変更がある、または `git fetch origin` 後にローカル `main` に `origin/main` 未反映のコミット（`ahead`・`diverged`）があれば、マージ前にエラー。
// PR-F-015：対象リポジトリで `issue/ISSUE` のオープン中の PR を1件に特定できなければ、または期待形式（`base=main`、タイトル＝Issue のタイトル、本文＝`Closes #ISSUE`）と一致しなければ、マージ前にエラー。
// PR-F-032：対象 worktree の `HEAD` と対象 PR の `headRefOid` が一致しなければ、マージ前にエラー。
// PR-F-016：マージ直前の `mergeable` が `MERGEABLE` 以外（`CONFLICTING`・`UNKNOWN`）なら、その判定を示してマージ前にエラー。
// PR-F-017：レビュー承認不足（`reviewDecision` が `REVIEW_REQUIRED`・`CHANGES_REQUESTED`）または保護・追従条件未達（`mergeStateStatus` が `BEHIND`・`BLOCKED`）なら、不足している条件を示してマージ前にエラー（レビュー未設定の空文字は通過）。
// PR-F-018：`statusCheckRollup` に実行中または未通過の CI チェックがあれば、その状態を示し、待機せずマージ前にエラー（チェック 0 件は通過）。
// PR-F-019：対象 PR の `closingIssuesReferences` に対象リポジトリの指定 Issue がなければ、マージ前にエラー。
// PR-F-022：マージ実行後に PR が `MERGED` になったことを確認できなければ、その状態を示してエラー。
// PR-F-023：マージ実行後に対象 Issue が `CLOSED` になり、`closedByPullRequestsReferences` にマージした PR が含まれることを確認できなければ、エラー。
// PR-F-025：マージまたは前後の確認に失敗したら、worktree とブランチを保持してエラー。
// 廃止（欠番）：PR-F-020、PR-F-024（#173 の `Closes #ISSUE` 固定方針に合わせ `Refs #ISSUE` を対象外としたため）
// 未作成：PR-F-013〜PR-F-019、PR-F-022、PR-F-023、PR-F-025、PR-F-029〜PR-F-032
@Suite @MainActor struct PRMergeTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"
    private let issueTitle = "CLI：whub pr merge を実装する"
    private let prNumber = 210

    // PR-F-021：事前確認を通過した PR を、確認した先端コミットを指定してマージする。
    // - 操作：`gh pr merge <PR番号> --repo <対象リポジトリ> --merge --match-head-commit <確認したheadRefOid>`
    // PR-F-033：PR の `MERGED` と Issue の `CLOSED` を確認した後に、親リポジトリで `git pull --ff-only origin main` を実行し、`HEAD` と `origin/main` が一致することを確認できなければ、エラー。
    // 未検証：pull 後に `HEAD` と `origin/main` が一致しない異常系。
    @Test func mergesOpenPRVerifiesClosedIssueAndFastForwardsProjectMain() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)

        var ghCalls: [[String]] = []
        try PRMerge.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead) {
                ghCalls.append($0)
            }
        )

        // PR-F-021 基準：事前確認後に PR 番号・リポジトリ・--merge・確認した headRefOid を指定してマージし、ブランチ削除指定は付けない。
        let mergeIndex = try #require(ghCalls.firstIndex { $0.starts(with: ["pr", "merge"]) })
        let mergeCall = ghCalls[mergeIndex]
        #expect(mergeCall.contains(String(prNumber)))
        #expect(optionValue("--repo", in: mergeCall) == "github.com/\(repository)")
        #expect(mergeCall.contains("--merge"))
        #expect(optionValue("--match-head-commit", in: mergeCall) == worktreeHead)
        #expect(!mergeCall.contains("--delete-branch") && !mergeCall.contains("-d"))

        // PR-F-012 基準：マージ実行後に PR の MERGED 状態と Issue の CLOSED・closedByPullRequestsReferences を再確認する。
        let postMergeCalls = ghCalls.suffix(from: mergeIndex + 1)
        let postPRView = try #require(postMergeCalls.first { $0.starts(with: ["pr", "view"]) })
        #expect((optionValue("--json", in: postPRView) ?? "").split(separator: ",").contains("state"))
        let postIssueView = try #require(postMergeCalls.first { $0.starts(with: ["issue", "view"]) })
        let postIssueFields = Set((optionValue("--json", in: postIssueView) ?? "").split(separator: ",").map(String.init))
        #expect(postIssueFields.isSuperset(of: ["state", "closedByPullRequestsReferences"]))

        // PR-F-033 基準：親リポジトリの main がマージ後の origin/main に fast-forward 更新され、worktree とブランチは保持される。
        let mergedOriginMain = try fixture.revParse("refs/heads/main", at: fixture.originURL)
        #expect(mergedOriginMain != initialMain)
        #expect(try fixture.revParse("HEAD", at: fixture.projectURL) == mergedOriginMain)
        #expect(try fixture.revParse("refs/remotes/origin/main", at: fixture.projectURL) == mergedOriginMain)
        try GitCommand.run(["merge-base", "--is-ancestor", worktreeHead, "HEAD"], at: fixture.projectURL.path)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    @Test func mergesApprovedPRWithoutChecksWhenOriginMainIsAhead() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("main-advance.txt", content: "ahead", message: "chore:advance main", in: fixture.seedURL)
        try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        let advancedMain = try fixture.revParse("refs/heads/main", at: fixture.originURL)

        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)

        try PRMerge.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRMergeGH(
                fixture: fixture,
                branch: worktree.branch,
                headRefOid: worktreeHead,
                reviewDecision: "APPROVED",
                statusCheckRollupJSON: "[]"
            )
        )

        // PR-F-012・PR-F-033 基準：origin/main が先行していても、APPROVED・CI 0件の MERGEABLE な PR をマージし親 main を最新へ同期できる。
        let mergedOriginMain = try fixture.revParse("refs/heads/main", at: fixture.originURL)
        #expect(try fixture.revParse("HEAD", at: fixture.projectURL) == mergedOriginMain)
        try GitCommand.run(["merge-base", "--is-ancestor", advancedMain, "HEAD"], at: fixture.projectURL.path)
        try GitCommand.run(["merge-base", "--is-ancestor", worktreeHead, "HEAD"], at: fixture.projectURL.path)
    }

    private func stubPRMergeGH(
        fixture: ProjectRepositoryFixture,
        branch: String,
        headRefOid: String,
        reviewDecision: String = "",
        statusCheckRollupJSON: String = #"[{"__typename":"CheckRun","name":"CI","status":"COMPLETED","conclusion":"SUCCESS"}]"#,
        onCall: (([String]) -> Void)? = nil
    ) -> GHCommand.Runner {
        var didMerge = false
        let prURL = "https://github.com/\(repository)/pull/\(prNumber)"
        let prListJSON = #"[{"number":\#(prNumber),"url":"\#(prURL)","title":"\#(issueTitle)","body":"Closes #\#(issueNumber)\n","baseRefName":"main","headRefName":"\#(branch)"}]"#
        return { arguments in
            onCall?(arguments)
            if arguments.starts(with: ["issue", "view"]) {
                return GHCommandResult(status: 0, standardOutput: issueViewJSON(merged: didMerge, prURL: prURL))
            }
            if arguments.starts(with: ["pr", "list"]) {
                return GHCommandResult(status: 0, standardOutput: didMerge ? "[]" : prListJSON)
            }
            if arguments.starts(with: ["pr", "view"]) {
                let json = prViewJSON(
                    merged: didMerge,
                    prURL: prURL,
                    headRefOid: headRefOid,
                    reviewDecision: reviewDecision,
                    statusCheckRollupJSON: statusCheckRollupJSON
                )
                return GHCommandResult(status: 0, standardOutput: json)
            }
            if arguments.starts(with: ["pr", "merge"]) {
                try fixture.mergeOriginBranchIntoMain(branch, message: "Merge pull request #\(prNumber)")
                didMerge = true
                return GHCommandResult(status: 0)
            }
            return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
        }
    }

    private func issueViewJSON(merged: Bool, prURL: String) -> String {
        let state = merged ? "CLOSED" : "OPEN"
        let closedBy = merged
            ? #"[{"number":\#(prNumber),"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"\#(prURL)"}]"#
            : "[]"
        return #"{"number":182,"title":"\#(issueTitle)","state":"\#(state)","closedByPullRequestsReferences":\#(closedBy)}"#
    }

    private func prViewJSON(
        merged: Bool,
        prURL: String,
        headRefOid: String,
        reviewDecision: String,
        statusCheckRollupJSON: String
    ) -> String {
        let state = merged ? "MERGED" : "OPEN"
        let mergeable = merged ? "UNKNOWN" : "MERGEABLE"
        let mergeStateStatus = merged ? "UNKNOWN" : "CLEAN"
        let closingRef = #"[{"number":182,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/\#(repository)/issues/182"}]"#
        return #"{"number":\#(prNumber),"url":"\#(prURL)","state":"\#(state)","mergeable":"\#(mergeable)","mergeStateStatus":"\#(mergeStateStatus)","reviewDecision":"\#(reviewDecision)","statusCheckRollup":\#(statusCheckRollupJSON),"headRefOid":"\#(headRefOid)","closingIssuesReferences":\#(closingRef)}"#
    }
}

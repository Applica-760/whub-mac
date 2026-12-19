import Foundation
import Testing
@testable import WhubCLI

private struct PRMergeStubConfig {
    var reviewDecision = ""
    var statusCheckRollupJSON = #"[{"__typename":"CheckRun","name":"CI","status":"COMPLETED","conclusion":"SUCCESS"}]"#
    var mergeStatus: Int32 = 0
    var mergeError = ""
    var postMergePRState = "MERGED"
    var postMergeIssueJSON: String?
}

// エラー時は理由を標準エラーに出して `exit 1`、引数過不足時は `usage` を標準エラーに出して `exit 2`（CLI入口の結合テストは WhubCLIIntegrationTests）。
// PR-F-012：`whub pr merge "Project名" "Issue番号"` で、指定した Issue の PR マージから親リポジトリの `main` 同期まで完了できる（成功時は標準出力なしで `exit 0`）。
// 未検証：標準出力なしと `exit 0`・引数過不足時の `exit 2`（WhubCLIIntegrationTests で検証）。
// 廃止（欠番）：PR-F-020、PR-F-024（#173 の `Closes #ISSUE` 固定方針に合わせ `Refs #ISSUE` を対象外としたため）
@Suite @MainActor struct PRMergeTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"
    private let issueTitle = "CLI：whub pr merge を実装する"
    private let prNumber = 210

    // PR-F-021：事前確認を通過した PR を、確認した先端コミットを指定してマージする。
    // - 操作：`gh pr merge <PR番号> --repo <対象リポジトリ> --merge --match-head-commit <確認したheadRefOid>`
    // PR-F-033：PR の `MERGED` と Issue の `CLOSED` を確認した後に、親リポジトリで `git pull --ff-only origin main` を実行し、`HEAD` と `origin/main` が一致することを確認できなければ、エラー。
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

        let config = PRMergeStubConfig(reviewDecision: "APPROVED", statusCheckRollupJSON: "[]")
        try PRMerge.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead, config: config)
        )

        // PR-F-012・PR-F-033 基準：origin/main が先行していても、APPROVED・CI 0件の MERGEABLE な PR をマージし親 main を最新へ同期できる。
        let mergedOriginMain = try fixture.revParse("refs/heads/main", at: fixture.originURL)
        #expect(try fixture.revParse("HEAD", at: fixture.projectURL) == mergedOriginMain)
        try GitCommand.run(["merge-base", "--is-ancestor", advancedMain, "HEAD"], at: fixture.projectURL.path)
        try GitCommand.run(["merge-base", "--is-ancestor", worktreeHead, "HEAD"], at: fixture.projectURL.path)
    }

    // PR-F-025：マージまたは前後の確認に失敗したら、worktree とブランチを保持してエラー。
    @Test func preservesWorktreeAndBranchesWhenMergeCommandFails() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)

        let config = PRMergeStubConfig(mergeStatus: 1, mergeError: "GraphQL: Head branch was modified.")
        // PR-F-025 基準：gh pr merge が失敗したらエラーになり、親 main・worktree・ローカル/リモートブランチを保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead, config: config)
            )
        }
        #expect(error == .ghCommandFailed("GraphQL: Head branch was modified."))
        #expect(try fixture.revParse("main", at: fixture.projectURL) == initialMain)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(try GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    // PR-F-022：マージ実行後に PR が `MERGED` になったことを確認できなければ、その状態を示してエラー。
    @Test(arguments: ["OPEN", "CLOSED"])
    func rejectsWhenPRStateIsNotMergedAfterMerge(_ postState: String) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)

        let config = PRMergeStubConfig(postMergePRState: postState)
        // PR-F-022 基準：マージ後の state が MERGED 以外なら状態を示してエラーになり、親 main 同期へ進まず worktree を保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead, config: config)
            )
        }
        #expect(error == .pullRequestNotMerged(state: postState))
        #expect(error?.errorDescription?.contains(postState) == true)
        #expect(try fixture.revParse("main", at: fixture.projectURL) == initialMain)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
    }

    // PR-F-023：マージ実行後に対象 Issue が `CLOSED` になり、`closedByPullRequestsReferences` にマージした PR が含まれることを確認できなければ、エラー。
    @Test(arguments: [
        (#"{"number":182,"title":"CLI：whub pr merge を実装する","state":"OPEN","closedByPullRequestsReferences":[]}"#, "OPEN"),
        (#"{"number":182,"title":"CLI：whub pr merge を実装する","state":"CLOSED","closedByPullRequestsReferences":[]}"#, "CLOSED"),
        (#"{"number":182,"title":"CLI：whub pr merge を実装する","state":"CLOSED","closedByPullRequestsReferences":[{"number":999,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/fixture-owner/fixture-repository/pull/999"}]}"#, "CLOSED"),
        (#"{"number":182,"title":"CLI：whub pr merge を実装する","state":"CLOSED","closedByPullRequestsReferences":[{"number":210,"repository":{"name":"other-repo","owner":{"login":"other-owner"}},"url":"https://github.com/other-owner/other-repo/pull/210"}]}"#, "CLOSED"),
    ])
    func rejectsWhenIssueIsNotClosedByMergedPR(_ postIssueJSON: String, expectedState: String) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)

        let config = PRMergeStubConfig(postMergeIssueJSON: postIssueJSON)
        // PR-F-023 基準：Issue が対象リポジトリのマージ済み PR で CLOSED になったと確認できなければエラーになり、親 main を更新せず worktree を保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead, config: config)
            )
        }
        #expect(error == .issueNotClosedByPullRequest(issueNumber: 182, pullRequestNumber: prNumber, state: expectedState))
        #expect(try fixture.revParse("main", at: fixture.projectURL) == initialMain)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
    }

    @Test func rejectsWhenPullWouldOverwriteAnUntrackedFileAfterMerge() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let untrackedFile = fixture.projectURL.appendingPathComponent("feature.txt")
        let localContent = Data("local draft".utf8)
        try localContent.write(to: untrackedFile)

        // PR-F-033 基準：マージ後の pull が未追跡ファイルの上書きで失敗したら、対象ファイルを示すエラーになり、親 main を変更しない。
        let error = #expect(throws: GitCommandError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead)
            )
        }
        #expect(error?.message.contains("feature.txt") == true)
        #expect(try fixture.revParse("refs/heads/main", at: fixture.originURL) != initialMain)
        #expect(try fixture.revParse("HEAD", at: fixture.projectURL) == initialMain)
        #expect(try Data(contentsOf: untrackedFile) == localContent)

        // PR-F-025 基準：マージ済みでも、親 main の同期に失敗したら worktree とローカル・リモートブランチを保持する。
        #expect(try fixture.revParse("HEAD", at: worktree.url) == worktreeHead)
        #expect(try GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    @Test func rejectsWhenSuccessfulPullLeavesOriginMainOutOfSync() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        try GitCommand.run(
            ["config", "--replace-all", "remote.origin.fetch", "+refs/heads/issue/*:refs/remotes/origin/issue/*"],
            at: fixture.projectURL.path
        )

        // PR-F-033 基準：pull で HEAD が更新されても、追跡対象外の origin/main が更新されず不一致なら、理由を示してエラーになる。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRMergeGH(fixture: fixture, branch: worktree.branch, headRefOid: worktreeHead)
            )
        }
        #expect(error?.errorDescription == "Local main HEAD does not match origin/main.")
        let mergedMain = try fixture.revParse("refs/heads/main", at: fixture.originURL)
        #expect(mergedMain != initialMain)
        #expect(try fixture.revParse("HEAD", at: fixture.projectURL) == mergedMain)
        #expect(try fixture.revParse("refs/remotes/origin/main", at: fixture.projectURL) == initialMain)

        // PR-F-025 基準：同期後の確認に失敗しても、worktree とローカル・リモートブランチを保持する。
        #expect(try fixture.revParse("HEAD", at: worktree.url) == worktreeHead)
        #expect(try GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    private func stubPRMergeGH(
        fixture: ProjectRepositoryFixture,
        branch: String,
        headRefOid: String,
        config: PRMergeStubConfig = PRMergeStubConfig(),
        onCall: (([String]) -> Void)? = nil
    ) -> GHCommand.Runner {
        var didMerge = false
        let prURL = "https://github.com/\(repository)/pull/\(prNumber)"
        let prListJSON = #"[{"number":\#(prNumber),"url":"\#(prURL)","title":"\#(issueTitle)","body":"Closes #\#(issueNumber)\n","baseRefName":"main","headRefName":"\#(branch)"}]"#
        return { arguments in
            onCall?(arguments)
            if arguments.starts(with: ["issue", "view"]) {
                let output = didMerge ? (config.postMergeIssueJSON ?? issueViewJSON(merged: true, prURL: prURL)) : issueViewJSON(merged: false, prURL: prURL)
                return GHCommandResult(status: 0, standardOutput: output)
            }
            if arguments.starts(with: ["pr", "list"]) {
                return GHCommandResult(status: 0, standardOutput: didMerge ? "[]" : prListJSON)
            }
            if arguments.starts(with: ["pr", "view"]) {
                return GHCommandResult(
                    status: 0,
                    standardOutput: prViewJSON(merged: didMerge, prURL: prURL, headRefOid: headRefOid, config: config)
                )
            }
            if arguments.starts(with: ["pr", "merge"]) {
                guard config.mergeStatus == 0 else {
                    return GHCommandResult(status: config.mergeStatus, standardError: config.mergeError)
                }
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
        config: PRMergeStubConfig
    ) -> String {
        let state = merged ? config.postMergePRState : "OPEN"
        let mergeable = merged ? "UNKNOWN" : "MERGEABLE"
        let mergeStateStatus = merged ? "UNKNOWN" : "CLEAN"
        let closingRef = #"[{"number":182,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/\#(repository)/issues/182"}]"#
        return #"{"number":\#(prNumber),"url":"\#(prURL)","state":"\#(state)","mergeable":"\#(mergeable)","mergeStateStatus":"\#(mergeStateStatus)","reviewDecision":"\#(config.reviewDecision)","statusCheckRollup":\#(config.statusCheckRollupJSON),"headRefOid":"\#(headRefOid)","closingIssuesReferences":\#(closingRef)}"#
    }
}

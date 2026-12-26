import Foundation
import Testing
@testable import WhubCLI

private struct PRCheckStubConfig {
    var prListJSON: String?
    var mergeable = "MERGEABLE"
    var mergeStateStatus = "CLEAN"
    var reviewDecision = ""
    var statusCheckRollupJSON = "[]"
    var closingIssuesJSON: String?
}

// マージ前の GitHub PR 条件チェック（PR-F-015〜PR-F-019）の検証。
// PR-F-015：対象リポジトリで `issue/ISSUE` のオープン中の PR を1件に特定できなければ、または期待形式（`base=main`、タイトル＝Issue のタイトル、本文＝`Closes #ISSUE`）と一致しなければ、マージ前にエラー。
// PR-F-017：レビュー承認不足（`reviewDecision` が `REVIEW_REQUIRED`・`CHANGES_REQUESTED`）または保護・追従条件未達（`mergeStateStatus` が `BEHIND`・`BLOCKED`）なら、不足している条件を示してマージ前にエラー（レビュー未設定の空文字は通過）。
@Suite struct PRMergeCheckTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"
    private let issueID = 182
    private let issueTitle = "CLI：whub pr merge を実装する"
    private let branch = "issue/182"
    private let prNumber = 210
    private let headRefOid = "0123456789abcdef0123456789abcdef01234567"

    @Test func rejectsWhenOpenPRIsMissing() {
        // PR-F-015 基準：オープン中の PR が 0 件ならブランチ名を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validateOpenPullRequestList("[]", issueNumber: issueID, title: issueTitle, branch: branch)
        }
        #expect(error == .openPullRequestNotFound(branch: branch))
        #expect(error?.errorDescription?.contains(branch) == true)
    }

    @Test func rejectsWhenMultipleOpenPRsExist() {
        let prListJSON = """
        [
          {"number":210,"url":"https://github.com/\(repository)/pull/210","title":"\(issueTitle)","body":"Closes #182","baseRefName":"main","headRefName":"issue/182"},
          {"number":211,"url":"https://github.com/\(repository)/pull/211","title":"\(issueTitle)","body":"Closes #182","baseRefName":"main","headRefName":"issue/182"}
        ]
        """

        // PR-F-015 基準：オープン中の PR が複数あれば1件に特定できずマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validateOpenPullRequestList(prListJSON, issueNumber: issueID, title: issueTitle, branch: branch)
        }
        #expect(error == .multipleOpenPullRequests(branch: branch, count: 2))
    }

    @Test(arguments: [
        (title: "別のタイトル", body: "Closes #182", base: "main"),
        (title: "CLI：whub pr merge を実装する", body: "Refs #182", base: "main"),
        (title: "CLI：whub pr merge を実装する", body: #"Closes #182\n補足説明"#, base: "main"),
        (title: "CLI：whub pr merge を実装する", body: "Closes #182", base: "develop"),
    ])
    func rejectsMismatchedOpenPRFormat(_ mismatch: (title: String, body: String, base: String)) {
        let prURL = "https://github.com/\(repository)/pull/\(prNumber)"
        let prListJSON = #"[{"number":\#(prNumber),"url":"\#(prURL)","title":"\#(mismatch.title)","body":"\#(mismatch.body)","baseRefName":"\#(mismatch.base)","headRefName":"issue/182"}]"#

        // PR-F-015 基準：base・タイトル・本文が期待形式と異なれば URL を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validateOpenPullRequestList(prListJSON, issueNumber: issueID, title: issueTitle, branch: branch)
        }
        #expect(error == .unexpectedOpenPullRequest(url: prURL))
        #expect(error?.errorDescription?.contains(prURL) == true)
    }

    // PR-F-016：マージ直前の `mergeable` が `MERGEABLE` 以外（`CONFLICTING`・`UNKNOWN`）なら、その判定を示してマージ前にエラー。
    @Test(arguments: ["CONFLICTING", "UNKNOWN"])
    func rejectsUnmergeablePR(_ mergeable: String) {
        let json = prViewJSON(headRefOid: headRefOid, config: PRCheckStubConfig(mergeable: mergeable))

        // PR-F-016 基準：mergeable が MERGEABLE 以外ならその判定を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validatePullRequestReady(json, issueNumber: issueID, repository: repository)
        }
        #expect(error == .notMergeable(mergeable))
        #expect(error?.errorDescription?.contains(mergeable) == true)
    }

    @Test(arguments: ["REVIEW_REQUIRED", "CHANGES_REQUESTED"])
    func rejectsUnsatisfiedReviewDecision(_ decision: String) {
        let json = prViewJSON(headRefOid: headRefOid, config: PRCheckStubConfig(reviewDecision: decision))

        // PR-F-017 基準：必須レビュー未承認なら判定を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validatePullRequestReady(json, issueNumber: issueID, repository: repository)
        }
        #expect(error == .reviewNotApproved(decision))
        #expect(error?.errorDescription?.contains(decision) == true)
    }

    @Test(arguments: ["BEHIND", "BLOCKED"])
    func rejectsUnreadyMergeStateStatus(_ state: String) {
        let json = prViewJSON(headRefOid: headRefOid, config: PRCheckStubConfig(mergeStateStatus: state))

        // PR-F-017 基準：main 未追従（BEHIND）や保護条件未達（BLOCKED）なら状態を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validatePullRequestReady(json, issueNumber: issueID, repository: repository)
        }
        #expect(error == .mergeStateNotReady(state))
        #expect(error?.errorDescription?.contains(state) == true)
    }

    // PR-F-018：`statusCheckRollup` に実行中または未通過の CI チェックがあれば、その状態を示し、待機せずマージ前にエラー（チェック 0 件は通過）。
    @Test(arguments: [
        (#"[{"__typename":"CheckRun","name":"whubTests","status":"IN_PROGRESS","conclusion":""}]"#, "IN_PROGRESS"),
        (#"[{"__typename":"CheckRun","name":"whubTests","status":"QUEUED","conclusion":""}]"#, "QUEUED"),
        (#"[{"__typename":"CheckRun","name":"SwiftLint","status":"COMPLETED","conclusion":"FAILURE"}]"#, "FAILURE"),
        (#"[{"__typename":"StatusContext","context":"ci/build","state":"PENDING"}]"#, "PENDING"),
        (#"[{"__typename":"StatusContext","context":"ci/build","state":"FAILURE"}]"#, "FAILURE"),
        (#"""
        [
          {"__typename":"CheckRun","name":"SwiftLint","status":"COMPLETED","conclusion":"SUCCESS"},
          {"__typename":"StatusContext","context":"ci/build","state":"PENDING"}
        ]
        """#, "PENDING"),
        (#"""
        [
          {"__typename":"StatusContext","context":"ci/build","state":"SUCCESS"},
          {"__typename":"CheckRun","name":"whubTests","status":"COMPLETED","conclusion":"FAILURE"}
        ]
        """#, "FAILURE"),
    ])
    func rejectsIncompleteOrFailedChecks(_ checksJSON: String, expectedState: String) {
        let json = prViewJSON(headRefOid: headRefOid, config: PRCheckStubConfig(statusCheckRollupJSON: checksJSON))

        // PR-F-018 基準：実行中または失敗の CI が1件でもあれば状態を示してエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validatePullRequestReady(json, issueNumber: issueID, repository: repository)
        }
        guard case let .checksNotPassed(summary) = error else {
            Issue.record("Expected checksNotPassed, got \(String(describing: error))")
            return
        }
        #expect(summary.contains(expectedState))
    }

    // PR-F-019：対象 PR の `closingIssuesReferences` に対象リポジトリの指定 Issue がなければ、マージ前にエラー。
    @Test(arguments: [
        "[]",
        #"[{"number":999,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/fixture-owner/fixture-repository/issues/999"}]"#,
        #"[{"number":182,"repository":{"name":"other-repo","owner":{"login":"other-owner"}},"url":"https://github.com/other-owner/other-repo/issues/182"}]"#,
    ])
    func rejectsWhenClosingIssueReferenceIsMissing(_ closingRefsJSON: String) {
        let json = prViewJSON(headRefOid: headRefOid, config: PRCheckStubConfig(closingIssuesJSON: closingRefsJSON))

        // PR-F-019 基準：対象リポジトリの指定 Issue が closingIssuesReferences に含まれなければマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.validatePullRequestReady(json, issueNumber: issueID, repository: repository)
        }
        #expect(error == .closingIssueNotLinked(issueNumber: issueID))
        #expect(error?.errorDescription?.contains(issueNumber) == true)
    }

    @Test func stopsBeforeMergeWhenOpenPRLookupFails() async throws {
        let (fixture, worktreeHead) = try await makePushedWorktree()
        defer { fixture.cleanup() }
        var calledView = false
        var calledMerge = false

        // PR-F-015 基準：PR 特定に失敗したら後続の pr view や pr merge を呼ばずにエラー。
        let error = await #expect(throws: PRMergeError.self) {
            try await PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubGH(headRefOid: worktreeHead, config: PRCheckStubConfig(prListJSON: "[]")) {
                    if $0.starts(with: ["pr", "view"]) { calledView = true }
                    if $0.starts(with: ["pr", "merge"]) { calledMerge = true }
                }
            )
        }
        #expect(error == .openPullRequestNotFound(branch: branch))
        #expect(!calledView)
        #expect(!calledMerge)
    }

    @Test func stopsBeforeMergeWithoutWaitingWhenChecksFail() async throws {
        let (fixture, worktreeHead) = try await makePushedWorktree()
        defer { fixture.cleanup() }
        let checksJSON = #"[{"__typename":"CheckRun","name":"whubTests","status":"IN_PROGRESS","conclusion":""}]"#
        var prViewCount = 0
        var calledMerge = false

        // PR-F-018 基準：実行中の CI があれば待機・再問い合わせせず、pr merge を呼ばずにエラー。
        let error = await #expect(throws: PRMergeError.self) {
            try await PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubGH(headRefOid: worktreeHead, config: PRCheckStubConfig(statusCheckRollupJSON: checksJSON)) {
                    if $0.starts(with: ["pr", "view"]) { prViewCount += 1 }
                    if $0.starts(with: ["pr", "merge"]) { calledMerge = true }
                }
            )
        }
        guard case let .checksNotPassed(summary) = error else {
            Issue.record("Expected checksNotPassed, got \(String(describing: error))")
            return
        }
        #expect(summary.contains("IN_PROGRESS"))
        #expect(prViewCount == 1)
        #expect(!calledMerge)
    }

    private func makePushedWorktree() async throws -> (ProjectRepositoryFixture, String) {
        let fixture = try await ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        let worktree = try fixture.addPushedWorktree(issueNumber: issueID)
        return (fixture, worktree.head)
    }

    private func prViewJSON(headRefOid: String, config: PRCheckStubConfig) -> String {
        let prURL = "https://github.com/\(repository)/pull/\(prNumber)"
        let defaultClosing = #"[{"number":182,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/\#(repository)/issues/182"}]"#
        let closingJSON = config.closingIssuesJSON ?? defaultClosing
        return #"{"number":\#(prNumber),"url":"\#(prURL)","state":"OPEN","mergeable":"\#(config.mergeable)","mergeStateStatus":"\#(config.mergeStateStatus)","reviewDecision":"\#(config.reviewDecision)","statusCheckRollup":\#(config.statusCheckRollupJSON),"headRefOid":"\#(headRefOid)","closingIssuesReferences":\#(closingJSON)}"#
    }

    private func stubGH(
        headRefOid: String,
        config: PRCheckStubConfig,
        onCall: @escaping ([String]) -> Void
    ) -> GHCommand.Runner {
        let prURL = "https://github.com/\(repository)/pull/\(prNumber)"
        let defaultList = #"[{"number":\#(prNumber),"url":"\#(prURL)","title":"\#(issueTitle)","body":"Closes #182","baseRefName":"main","headRefName":"issue/182"}]"#
        let prListJSON = config.prListJSON ?? defaultList
        let prViewJSON = prViewJSON(headRefOid: headRefOid, config: config)
        let issueJSON = #"{"number":182,"title":"\#(issueTitle)","state":"OPEN","closedByPullRequestsReferences":[]}"#
        return { arguments in
            onCall(arguments)
            if arguments.starts(with: ["issue", "view"]) { return GHCommandResult(status: 0, standardOutput: issueJSON) }
            if arguments.starts(with: ["pr", "list"]) { return GHCommandResult(status: 0, standardOutput: prListJSON) }
            if arguments.starts(with: ["pr", "view"]) { return GHCommandResult(status: 0, standardOutput: prViewJSON) }
            if arguments.starts(with: ["pr", "merge"]) {
                return GHCommandResult(status: 1, standardError: "Unexpected pr merge call")
            }
            return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
        }
    }
}

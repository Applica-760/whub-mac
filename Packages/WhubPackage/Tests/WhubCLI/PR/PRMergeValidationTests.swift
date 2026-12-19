import Foundation
import Testing
@testable import WhubCLI
import WhubCore

private enum DirtyMergeWorktreeState {
    case modified
    case staged
    case untracked
}

private enum DirtyProjectState {
    case modified
    case staged
}

// PR マージ前の副作用抑制とローカル Git 状態の事前検証（Project 解決は ProjectTests、Issue 確認は GHCommandTests へ集約）。
// PR-F-030：対象の worktree が存在しない、現在ブランチが `issue/ISSUE` でない、または未コミットの変更・未追跡ファイルがあれば、マージ前にエラー。
// PR-F-031：親リポジトリが `main` ブランチでない、未コミットの変更がある、または `git fetch origin` 後にローカル `main` に `origin/main` 未反映のコミット（`ahead`・`diverged`）があれば、マージ前にエラー。
@Suite @MainActor struct PRMergeValidationTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"
    private let issueTitle = "CLI：whub pr merge を実装する"

    // PR-F-013：Whub に未登録の Project 名なら、マージ前にエラー。
    @Test func rejectsUnregisteredProjectBeforeCallingGH() throws {
        let container = try makeTestWorkspaceContainer()
        var queriedGH = false

        // PR-F-013 基準：未登録の Project 名は理由を示してエラーになり、gh を呼ばない。
        let error = #expect(throws: ProjectStoreError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(error == .projectNotFound(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
        #expect(!queriedGH)
    }

    // PR-F-029：Issue 番号が不正、または対象 Project の `gitURL` が未設定なら、マージ前にエラー。
    @Test func rejectsInvalidIssueTargetBeforeCallingGH() throws {
        let container = try makeTestProjectContainer(projectName: projectName, gitURL: "https://github.com/\(repository).git")
        var queriedGH = false

        // PR-F-029 基準：不正な入力は gh を呼ばずマージ前にエラーになる。
        let error = #expect(throws: GHCommandError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: "0",
                makeContainer: { container },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(error == .invalidIssueNumber("0"))
        #expect(!queriedGH)
    }

    // PR-F-014：Project の GitURL から指定の Issue を確認できなければ、マージ前にエラー。
    // 未検証：認証や通信の失敗で Issue を確認できない場合。
    @Test func rejectsMissingIssueBeforeMergeAndPreservesRepositoryState() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let initialMain = try fixture.revParse("main", at: fixture.projectURL)
        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        var ghCalls: [[String]] = []

        // PR-F-014 基準：対象リポジトリの Issue 確認でエラーになり、マージせず main・worktree を維持する。
        let error = #expect(throws: GHCommandError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: missingIssueGH(issueNumber: issueNumber) { ghCalls.append($0) }
            )
        }
        #expect(error == .issueNotFound(182))
        #expect(error?.errorDescription?.contains("Issue was not found: \(issueNumber)") == true)
        let issueCall = try #require(ghCalls.first)
        #expect(issueCall.starts(with: ["issue", "view"]))
        #expect(issueCall.contains(issueNumber))
        #expect(optionValue("--repo", in: issueCall) == "github.com/\(repository)")
        #expect(!ghCalls.contains { $0.starts(with: ["pr", "merge"]) })
        #expect(try fixture.revParse("main", at: fixture.projectURL) == initialMain)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
    }

    @Test func rejectsMissingWorktree() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktreeURL = fixture.worktreeURL(issueNumber: 182)
        let mainHead = try fixture.revParse("main", at: fixture.projectURL)
        var calledMerge = false

        // PR-F-030 基準：対象 worktree が存在しない場合はパスを示してエラーになり、マージしない。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: mainHead) { calledMerge = true }
            )
        }
        #expect(error == .worktreeNotFound(worktreeURL.path))
        #expect(error?.errorDescription?.contains(worktreeURL.path) == true)
        #expect(!calledMerge)
    }

    @Test func rejectsUnexpectedWorktreeBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)
        try GitCommand.run(["checkout", "-q", "-b", "other-branch"], at: worktree.url.path)
        var calledMerge = false

        // PR-F-030・PR-F-025 基準：worktree の現在ブランチが issue/ISSUE と異なればマージせずエラー、worktree とブランチを保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .unexpectedWorktreeBranch(expected: worktree.branch, actual: "other-branch"))
        #expect(error?.errorDescription?.contains(worktree.branch) == true)
        #expect(error?.errorDescription?.contains("other-branch") == true)
        #expect(!calledMerge)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    @Test(arguments: [DirtyMergeWorktreeState.modified, .staged, .untracked])
    private func rejectsDirtyWorktree(_ state: DirtyMergeWorktreeState) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)
        switch state {
        case .modified:
            try Data("modified".utf8).write(to: worktree.url.appendingPathComponent("README.md"))
        case .staged:
            try Data("staged".utf8).write(to: worktree.url.appendingPathComponent("staged.txt"))
            try GitCommand.run(["add", "staged.txt"], at: worktree.url.path)
        case .untracked:
            try Data("untracked".utf8).write(to: worktree.url.appendingPathComponent("untracked.txt"))
        }

        var calledMerge = false
        // PR-F-030・PR-F-025 基準：worktree に未コミット変更や未追跡ファイルがあればマージせずエラー、worktree とブランチを保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .dirtyWorktree(worktree.url.path))
        #expect(error?.errorDescription?.contains(worktree.url.path) == true)
        #expect(!calledMerge)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    @Test func rejectsUnexpectedProjectBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)
        try GitCommand.run(["checkout", "-q", "-b", "other-main"], at: fixture.projectURL.path)
        var calledMerge = false

        // PR-F-031・PR-F-025 基準：親リポジトリが main ブランチでなければマージせずエラー、worktree とブランチを保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .unexpectedProjectBranch(expected: "main", actual: "other-main"))
        #expect(error?.errorDescription?.contains("main") == true)
        #expect(error?.errorDescription?.contains("other-main") == true)
        #expect(!calledMerge)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
    }

    @Test(arguments: [DirtyProjectState.modified, .staged])
    private func rejectsDirtyProjectRepository(_ state: DirtyProjectState) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)
        switch state {
        case .modified:
            try Data("modified".utf8).write(to: fixture.projectURL.appendingPathComponent("README.md"))
        case .staged:
            try Data("staged".utf8).write(to: fixture.projectURL.appendingPathComponent("staged.txt"))
            try GitCommand.run(["add", "staged.txt"], at: fixture.projectURL.path)
        }

        var calledMerge = false
        // PR-F-031・PR-F-025 基準：親リポジトリに未コミット変更があればマージせずエラー、worktree を保持する。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .dirtyProjectRepository(fixture.projectURL.path))
        #expect(error?.errorDescription?.contains(fixture.projectURL.path) == true)
        #expect(!calledMerge)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
    }

    @Test(arguments: [MainSyncDifference.ahead, .diverged])
    func rejectsUnpushedLocalMain(_ difference: MainSyncDifference) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)
        if difference == .diverged {
            try fixture.addCommit("remote.txt", content: "remote", message: "chore:remote", in: fixture.seedURL)
            try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        }
        try fixture.addCommit("local-main.txt", content: "local", message: "chore:local", in: fixture.projectURL)
        let localMainBefore = try fixture.revParse("main", at: fixture.projectURL)

        var calledMerge = false
        // PR-F-031・PR-F-025 基準：ローカル main が origin/main 未反映（ahead / diverged）なら理由を示してマージせずエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .mainNotSynced(difference))
        let expectedReason = difference == .ahead ? "ahead" : "diverged"
        #expect(error?.errorDescription?.contains("main") == true)
        #expect(error?.errorDescription?.contains("origin/main") == true)
        #expect(error?.errorDescription?.contains(expectedReason) == true)
        #expect(try fixture.revParse("main", at: fixture.projectURL) == localMainBefore)
        #expect(!calledMerge)
    }

    // PR-F-032：対象 worktree の `HEAD` と対象 PR の `headRefOid` が一致しなければ、マージ前にエラー。
    @Test func rejectsMismatchedWorktreeHeadCommit() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 182, pushInitialBranch: true)
        try fixture.addCommit("pushed.txt", content: "pushed", message: "feat:pushed", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let pushedHead = try fixture.revParse("HEAD", at: worktree.url)

        try fixture.addCommit("unpushed.txt", content: "unpushed", message: "feat:unpushed", in: worktree.url)
        let localHead = try fixture.revParse("HEAD", at: worktree.url)
        let mainBefore = try fixture.revParse("main", at: fixture.projectURL)

        var calledMerge = false
        // PR-F-032・PR-F-025 基準：未 push コミット等で worktree HEAD と PR headRefOid が異なれば両 SHA を示してマージ前にエラー。
        let error = #expect(throws: PRMergeError.self) {
            try PRMerge.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubValidationGH(headRefOid: pushedHead) { calledMerge = true }
            )
        }
        #expect(error == .headCommitMismatch(local: localHead, pullRequest: pushedHead))
        #expect(error?.errorDescription?.contains(localHead) == true)
        #expect(error?.errorDescription?.contains(pushedHead) == true)
        #expect(!calledMerge)
        #expect(try fixture.revParse("main", at: fixture.projectURL) == mainBefore)
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }

    private func stubValidationGH(
        headRefOid: String,
        onMerge: @escaping () -> Void
    ) -> GHCommand.Runner {
        let issueTitle = issueTitle
        let prURL = "https://github.com/\(repository)/pull/210"
        let prListJSON = #"[{"number":210,"url":"\#(prURL)","title":"\#(issueTitle)","body":"Closes #182","baseRefName":"main","headRefName":"issue/182"}]"#
        let prViewJSON = #"{"number":210,"url":"\#(prURL)","state":"OPEN","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"","statusCheckRollup":[],"headRefOid":"\#(headRefOid)","closingIssuesReferences":[{"number":182,"repository":{"name":"fixture-repository","owner":{"login":"fixture-owner"}},"url":"https://github.com/\#(repository)/issues/182"}]}"#
        return { arguments in
            if arguments.starts(with: ["issue", "view"]) {
                return GHCommandResult(status: 0, standardOutput: #"{"number":182,"title":"\#(issueTitle)","state":"OPEN","closedByPullRequestsReferences":[]}"#)
            }
            if arguments.starts(with: ["pr", "list"]) {
                return GHCommandResult(status: 0, standardOutput: prListJSON)
            }
            if arguments.starts(with: ["pr", "view"]) {
                return GHCommandResult(status: 0, standardOutput: prViewJSON)
            }
            if arguments.starts(with: ["pr", "merge"]) {
                onMerge()
                return GHCommandResult(status: 1, standardError: "Unexpected pr merge call during pre-validation")
            }
            return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
        }
    }
}

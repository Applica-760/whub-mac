import Foundation
import Testing
@testable import WhubCLI
import WhubCore

private struct UnmatchedClosedPRCase {
    let issueJSON: String
    let prViewJSON: String?
}

// エラー時は理由を標準エラーに出して `exit 1`、引数過不足時は `usage` を標準エラーに出して `exit 2`（CLI入口の結合テストは WhubCLIIntegrationTests、ローカル Git 事前確認は WorktreeRemoveValidationTests、Project/Issue 入力の網羅検証は ProjectTests・GHCommandTests）。
// WT-F-010：`whub wt rm "Project名" "Issue番号"` で対象の worktree とローカル・リモートの `issue/ISSUE` ブランチを削除できる（成功時は標準出力なしで `exit 0`）。
// WT-F-018：確認を通過した worktree を、強制オプションなしで削除する。
// - 操作：親リポジトリで `git worktree remove <worktreeパス>` を実行する。
// WT-F-019：削除後もディレクトリまたは `git worktree list` の登録が残っていれば、エラー。
// WT-F-025：worktree の削除確認後、ローカルの `issue/ISSUE` を `git branch -d`（強制なし）で削除し、リモートにあれば `git push origin --delete` で削除して双方の不在を確認する（リモートに無ければ削除済みとして正常完了。事前確認失敗時は worktree と両ブランチを保持）。
// 廃止（欠番）：WT-F-020（正常完了時にローカル・リモート両ブランチも削除する仕様変更のため）
// 未検証：標準出力なしと `exit 0`・引数過不足時の `exit 2`（WhubCLIIntegrationTests で検証）、`git worktree remove` が終了コード 0 で成功しつつディレクトリまたは `git worktree list` の登録が残る異常系。
@Suite struct WorktreeRemoveTests {
    private typealias Support = WorktreeRemoveTestSupport

    // WT-F-011：Whub に未登録の Project 名、未設定の `gitURL`、または不正な Issue 番号なら、削除前にエラー。
    @Test func rejectsUnregisteredProjectAndInvalidConfiguration() async throws {
        let emptyContainer = try await makeTestWorkspaceContainer()
        var queriedGH = false

        // WT-F-011 基準：未登録の Project 名は gh を呼ばずエラーになる。
        let missingProject = await #expect(throws: ProjectStoreError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { emptyContainer },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(missingProject == .projectNotFound(Support.projectName))
        #expect(!queriedGH)

        // WT-F-011 基準：gitURL 未設定の Project は gh を呼ばずエラーになる。
        let missingGitURLContainer = try await makeTestProjectContainer(projectName: Support.projectName, gitURL: nil)
        let missingGitURL = await #expect(throws: ProjectStoreError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { missingGitURLContainer },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(missingGitURL == .missingGitURL(Support.projectName))
        #expect(!queriedGH)

        // WT-F-011 基準：不正な Issue 番号は gh を呼ばずエラーになる。
        let validContainer = try await makeTestProjectContainer(
            projectName: Support.projectName,
            gitURL: "https://github.com/\(Support.repository).git"
        )
        let invalidIssue = await #expect(throws: GHCommandError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: "0",
                makeContainer: { validContainer },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(invalidIssue == .invalidIssueNumber("0"))
        #expect(!queriedGH)
    }

    // WT-F-012：Project の GitURL から指定の Issue を確認できなければ、削除前にエラー（不在と認証・通信失敗を区別）。
    @Test func rejectsMissingIssueAndLookupFailureBeforeRemoval() async throws {
        let fixture = try await ProjectRepositoryFixture.make(projectName: Support.projectName, repository: Support.repository)
        defer { fixture.cleanup() }
        let worktree = try fixture.addWorktree(issueNumber: Support.issueNumber, pushInitialBranch: true)

        // WT-F-012 基準：対象リポジトリで Issue 不在なら issueNotFound になり、worktree と両ブランチを保持する。
        var issueCall: [String] = []
        let notFound = await #expect(throws: GHCommandError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: missingIssueGH(issueNumber: Support.issueNumberText) { issueCall = $0 }
            )
        }
        #expect(notFound == .issueNotFound(Support.issueNumber))
        #expect(issueCall.starts(with: ["issue", "view", Support.issueNumberText]))
        #expect(optionValue("--repo", in: issueCall) == "github.com/\(Support.repository)")
        try Support.expectPreserved(fixture: fixture, worktree: worktree)

        // WT-F-012 基準：認証・通信失敗は gh の理由を返し、worktree と両ブランチを保持する。
        let authError = await #expect(throws: GHCommandError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: { _ in GHCommandResult(status: 4, standardError: "You are not logged into any GitHub hosts.\n") }
            )
        }
        #expect(authError == .issueLookupFailed("You are not logged into any GitHub hosts."))
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }

    // WT-F-014：対象 Issue が `CLOSED` であり、`closedByPullRequestsReferences` の対象リポジトリ PR に `MERGED` かつ `issue/ISSUE -> main` の PR を確認できなければ、削除前にエラー。
    @Test(arguments: [
        UnmatchedClosedPRCase(issueJSON: Support.closedIssueJSON(state: "OPEN", references: []), prViewJSON: nil),
        UnmatchedClosedPRCase(issueJSON: Support.closedIssueJSON(references: []), prViewJSON: nil),
        UnmatchedClosedPRCase(
            issueJSON: Support.closedIssueJSON(references: [(Support.prNumber, "other-owner", "other-repo")]),
            prViewJSON: nil
        ),
        UnmatchedClosedPRCase(
            issueJSON: Support.closedIssueJSON(),
            prViewJSON: Support.prViewJSON(state: "CLOSED")
        ),
        UnmatchedClosedPRCase(
            issueJSON: Support.closedIssueJSON(),
            prViewJSON: Support.prViewJSON(head: "other-branch")
        ),
        UnmatchedClosedPRCase(
            issueJSON: Support.closedIssueJSON(),
            prViewJSON: Support.prViewJSON(base: "develop")
        ),
    ])
    private func rejectsWhenIssueIsNotClosedByMatchingMergedPR(_ testCase: UnmatchedClosedPRCase) async throws {
        let fixture = try await ProjectRepositoryFixture.make(projectName: Support.projectName, repository: Support.repository)
        defer { fixture.cleanup() }
        let worktree = try fixture.addWorktree(issueNumber: Support.issueNumber, pushInitialBranch: true)

        var prViewCalls: [[String]] = []
        let prResults = testCase.prViewJSON.map { [Support.prNumber: GHCommandResult(status: 0, standardOutput: $0)] } ?? [:]

        // WT-F-014 基準：対象リポジトリの issue/ISSUE -> main の MERGED PR で閉じたことを確認できなければエラーになり、worktree と両ブランチを保持する。
        let error = await #expect(throws: WorktreeRemoveError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH(issueJSON: testCase.issueJSON, prResults: prResults) { prViewCalls.append($0) }
            )
        }
        #expect(error == .issueNotClosedByMergedPR(issueNumber: Support.issueNumber, branch: worktree.branch))
        #expect(error?.errorDescription?.contains(Support.issueNumberText) == true)
        #expect(error?.errorDescription?.contains(worktree.branch) == true)
        if testCase.prViewJSON == nil {
            #expect(prViewCalls.isEmpty)
        } else {
            let call = try #require(prViewCalls.first)
            #expect(prViewCalls.count == 1)
            #expect(call.starts(with: ["pr", "view", String(Support.prNumber)]))
            #expect(optionValue("--repo", in: call) == "github.com/\(Support.repository)")
        }
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }

    @Test func rejectsWhenPRViewFails() async throws {
        let fixture = try await ProjectRepositoryFixture.make(projectName: Support.projectName, repository: Support.repository)
        defer { fixture.cleanup() }
        let worktree = try fixture.addWorktree(issueNumber: Support.issueNumber, pushInitialBranch: true)
        var prViewCall: [String] = []

        // WT-F-014 基準：pr view の取得に失敗したら gh の理由を返し、worktree と両ブランチを保持する。
        let error = await #expect(throws: WorktreeRemoveError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH(
                    prResults: [Support.prNumber: GHCommandResult(status: 1, standardError: "error connecting to api.github.com\n")],
                    onPRView: { prViewCall = $0 }
                )
            )
        }
        #expect(error == .ghCommandFailed("error connecting to api.github.com"))
        #expect(optionValue("--repo", in: prViewCall) == "github.com/\(Support.repository)")
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }

    @Test func removesWorktreeAndDeletesLocalAndRemoteBranches() async throws {
        let (fixture, worktree, featureCommit) = try await Support.makeMergedFixture()
        defer { fixture.cleanup() }
        let otherWorktree = try fixture.addWorktree(issueNumber: 192, pushInitialBranch: true)
        var prViewCalls: [[String]] = []

        try await WorktreeRemove.run(
            projectName: Support.projectName,
            issueNumber: Support.issueNumberText,
            makeContainer: { fixture.container },
            runGH: Support.stubGH(
                issueJSON: Support.closedIssueJSON(references: [
                    (219, Support.owner, Support.repositoryName),
                    (Support.prNumber, Support.owner, Support.repositoryName),
                ]),
                prResults: [
                    219: GHCommandResult(status: 0, standardOutput: Support.prViewJSON(head: "other-branch")),
                    Support.prNumber: GHCommandResult(status: 0, standardOutput: Support.prViewJSON()),
                ],
                onPRView: { prViewCalls.append($0) }
            )
        )

        // WT-F-014 基準：参照 PR ごとに対象リポジトリを指定して pr view で照合する。
        #expect(prViewCalls.count == 2)
        #expect(prViewCalls.allSatisfy { optionValue("--repo", in: $0) == "github.com/\(Support.repository)" })

        // WT-F-018・WT-F-019 基準：対象 worktree のディレクトリと git worktree list 登録が消え、他の worktree は残る。
        #expect(!FileManager.default.fileExists(atPath: worktree.url.path))
        let worktreeList = try GitCommand.run(["worktree", "list", "--porcelain"], at: fixture.projectURL.path)
        let resolvedRemovedPath = worktree.url.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(!worktreeList.contains("worktree \(resolvedRemovedPath)"))
        #expect(FileManager.default.fileExists(atPath: otherWorktree.url.path))

        // WT-F-010・WT-F-025 基準：ローカル・リモートの issue/ISSUE ブランチが両方削除され、main のマージ履歴は残る。
        #expect(try !GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(!fixture.remoteBranchExists(worktree.branch))
        #expect(try GitCommand.isAncestor(featureCommit, of: "main", at: fixture.projectURL.path))
    }

    @Test func succeedsWhenRemoteBranchWasAlreadyDeleted() async throws {
        let (fixture, worktree, _) = try await Support.makeMergedFixture()
        defer { fixture.cleanup() }
        try GitCommand.run(["push", "-q", "origin", "--delete", worktree.branch], at: fixture.projectURL.path)
        try #require(!fixture.remoteBranchExists(worktree.branch))

        try await WorktreeRemove.run(
            projectName: Support.projectName,
            issueNumber: Support.issueNumberText,
            makeContainer: { fixture.container },
            runGH: Support.stubGH()
        )

        // WT-F-025 基準：リモートに issue/ISSUE がすでに無くてもエラーにならず、worktree とローカルブランチを削除して完了する。
        #expect(!FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(try !GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(!fixture.remoteBranchExists(worktree.branch))
    }

    @Test func rejectsLockedWorktreeWithoutForceAndPreservesBranches() async throws {
        let (fixture, worktree, _) = try await Support.makeMergedFixture()
        defer { fixture.cleanup() }
        try GitCommand.run(["worktree", "lock", worktree.url.path], at: fixture.projectURL.path)
        defer { _ = try? GitCommand.run(["worktree", "unlock", worktree.url.path], at: fixture.projectURL.path) }

        // WT-F-018 基準：強制オプションを使わないためロックされた worktree は git worktree remove が失敗し、worktree と両ブランチが残る。
        let error = await #expect(throws: GitCommandError.self) {
            try await WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH()
            )
        }
        #expect(error?.message.localizedCaseInsensitiveContains("locked") == true)
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }
}

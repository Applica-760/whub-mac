import Foundation
import Testing
@testable import WhubCLI

private enum UnregisteredWorktreeCase {
    case missingDirectory
    case unregisteredPlainDirectory
    case differentBranch
    case differentPath
}

private enum DirtyRemoveWorktreeState {
    case modified
    case staged
    case untracked
}

// worktree 削除前のローカル Git・worktree 状態の事前検証（WT-F-013、WT-F-015〜WT-F-017）。
@Suite @MainActor struct WorktreeRemoveValidationTests {
    private typealias Support = WorktreeRemoveTestSupport

    // WT-F-013：親リポジトリの worktree 登録に対象のパスと `issue/ISSUE` の組み合わせがなければ、削除前にエラー。
    @Test(arguments: [
        UnregisteredWorktreeCase.missingDirectory,
        .unregisteredPlainDirectory,
        .differentBranch,
        .differentPath,
    ])
    private func rejectsUnregisteredOrMismatchedWorktree(_ testCase: UnregisteredWorktreeCase) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: Support.projectName, repository: Support.repository)
        defer { fixture.cleanup() }
        let worktreeURL = fixture.worktreeURL(issueNumber: Support.issueNumber)
        let branch = "issue/\(Support.issueNumberText)"
        var alternateURL: URL?

        switch testCase {
        case .missingDirectory:
            break
        case .unregisteredPlainDirectory:
            try FileManager.default.createDirectory(at: worktreeURL, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: worktreeURL.appendingPathComponent("note.txt"))
        case .differentBranch:
            let worktree = try fixture.addWorktree(issueNumber: Support.issueNumber, pushInitialBranch: true)
            try GitCommand.run(["checkout", "-q", "-b", "other-branch"], at: worktree.url.path)
        case .differentPath:
            let other = fixture.base.appendingPathComponent("worktrees/other-location")
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try GitCommand.run(["worktree", "add", "-b", branch, other.path, "main"], at: fixture.projectURL.path)
            alternateURL = other
        }

        // WT-F-013 基準：対象パスと issue/ISSUE の組み合わせが worktree 登録になければエラーになり、既存ディレクトリやブランチを削除しない。
        let error = #expect(throws: WorktreeRemoveError.self) {
            try WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH()
            )
        }
        #expect(error == .worktreeNotRegistered(path: worktreeURL.path, branch: branch))
        #expect(error?.errorDescription?.contains(worktreeURL.path) == true)
        #expect(error?.errorDescription?.contains(branch) == true)

        if testCase == .unregisteredPlainDirectory {
            #expect(FileManager.default.fileExists(atPath: worktreeURL.appendingPathComponent("note.txt").path))
        }
        if testCase == .differentBranch {
            try Support.expectPreserved(fixture: fixture, worktree: (worktreeURL, branch))
        }
        if let alternateURL {
            #expect(FileManager.default.fileExists(atPath: alternateURL.path))
            #expect(try GitCommand.refExists("refs/heads/\(branch)", at: fixture.projectURL.path))
        }
    }

    // WT-F-015：`git fetch origin` 後に親リポジトリの `main` と `origin/main` が一致しなければ、削除前にエラー。
    @Test(arguments: [MainSyncDifference.behind, .ahead, .diverged])
    func rejectsUnsyncedMain(_ difference: MainSyncDifference) throws {
        let (fixture, worktree, _) = try Support.makeMergedFixture()
        defer { fixture.cleanup() }

        if difference == .behind || difference == .diverged {
            try fixture.addCommit("remote.txt", content: "remote", message: "chore:remote", in: fixture.seedURL)
            try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        }
        if difference == .ahead || difference == .diverged {
            try fixture.addCommit("local.txt", content: "local", message: "chore:local", in: fixture.projectURL)
        }
        let mainHeadBefore = try fixture.revParse("main", at: fixture.projectURL)

        // WT-F-015 基準：fetch 後に main と origin/main が不一致なら理由を示してエラーになり、main・worktree・両ブランチを保持する。
        let error = #expect(throws: WorktreeRemoveError.self) {
            try WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH()
            )
        }
        #expect(error == .mainNotSynced(difference))
        let expectedReason = switch difference {
        case .behind: "behind"
        case .ahead: "ahead"
        case .diverged: "diverged"
        }
        #expect(error?.errorDescription?.contains("main") == true)
        #expect(error?.errorDescription?.contains("origin/main") == true)
        #expect(error?.errorDescription?.contains(expectedReason) == true)
        #expect(try fixture.revParse("main", at: fixture.projectURL) == mainHeadBefore)
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }

    // WT-F-016：対象の worktree に未コミットの変更や未追跡ファイルがあれば、削除前にエラー。
    @Test(arguments: [DirtyRemoveWorktreeState.modified, .staged, .untracked])
    private func rejectsDirtyWorktree(_ state: DirtyRemoveWorktreeState) throws {
        let (fixture, worktree, _) = try Support.makeMergedFixture()
        defer { fixture.cleanup() }

        switch state {
        case .modified:
            try Data("modified".utf8).write(to: worktree.url.appendingPathComponent("README.md"))
        case .staged:
            try Data("staged".utf8).write(to: worktree.url.appendingPathComponent("staged.txt"))
            try GitCommand.run(["add", "staged.txt"], at: worktree.url.path)
        case .untracked:
            try Data("untracked".utf8).write(to: worktree.url.appendingPathComponent("untracked.txt"))
        }

        // WT-F-016 基準：未コミット変更または未追跡ファイルがあればパスを示してエラーになり、worktree と両ブランチを保持する。
        let error = #expect(throws: WorktreeRemoveError.self) {
            try WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH()
            )
        }
        #expect(error == .dirtyWorktree(worktree.url.path))
        #expect(error?.errorDescription?.contains(worktree.url.path) == true)
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }

    // WT-F-017：`issue/ISSUE` の先端が `main` に取り込まれていなければ、削除前にエラー。
    // - 操作：`git merge-base --is-ancestor issue/ISSUE main` で確認する。
    @Test func rejectsUnmergedIssueBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: Support.projectName, repository: Support.repository)
        defer { fixture.cleanup() }
        let worktree = try fixture.addWorktree(issueNumber: Support.issueNumber, pushInitialBranch: true)
        try fixture.addCommit("unmerged.txt", content: "wip", message: "feat:unmerged", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)

        // WT-F-017 基準：issue/ISSUE の先端が main に取り込まれていなければエラーになり、worktree と両ブランチを保持する。
        let error = #expect(throws: WorktreeRemoveError.self) {
            try WorktreeRemove.run(
                projectName: Support.projectName,
                issueNumber: Support.issueNumberText,
                makeContainer: { fixture.container },
                runGH: Support.stubGH()
            )
        }
        #expect(error == .branchNotMergedIntoMain(branch: worktree.branch))
        #expect(error?.errorDescription?.contains(worktree.branch) == true)
        #expect(error?.errorDescription?.contains("main") == true)
        try Support.expectPreserved(fixture: fixture, worktree: worktree)
    }
}

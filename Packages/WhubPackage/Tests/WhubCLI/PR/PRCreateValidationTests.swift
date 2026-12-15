import Foundation
import Testing
@testable import WhubCLI
import WhubCore

private enum DirtyWorktreeState {
    case modified
    case staged
    case untracked
}

// PR 作成前（push 前）の入力・Project・Issue・ローカル Git 状態の検証。
@Suite @MainActor struct PRCreateValidationTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "173"
    private let issueTitle = "CLI：whub pr create を実装する"

    // PR-F-002：Whub に未登録の Project 名なら、push 前にエラー。
    @Test func rejectsUnregisteredProject() throws {
        let container = try makeTestWorkspaceContainer()
        var queriedGH = false

        // PR-F-002 基準：未登録の Project 名と理由が分かるエラーになる。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(error == .projectNotFound(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
        #expect(error?.errorDescription?.contains("Project was not found") == true)

        // PR-F-002 基準：gh へ問い合わせない。
        #expect(!queriedGH)
    }

    // PR-F-003：Project の GitURL から指定の Issue を確認できなければ、push 前にエラー。
    // 未検証：認証や通信の失敗で Issue を確認できない場合。
    @Test func rejectsMissingIssueInProjectRepository() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        let remoteHeadBefore = try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
        try fixture.addCommit("change.txt", content: "updated", message: "feat:change", in: worktree.url)
        var arguments: [String] = []

        // PR-F-003 基準：エラー内容に `Issue was not found: <番号>` が出る。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: missingIssueGH { arguments = $0 }
            )
        }
        #expect(error == .issueNotFound(173))
        #expect(error?.errorDescription?.contains("Issue was not found: \(issueNumber)") == true)

        // PR-F-003 基準：登録済みの GitURL が示すリポジトリと、指定の Issue 番号を問い合わせに使う。
        #expect(arguments.contains(issueNumber))
        #expect(optionValue("--repo", in: arguments) == "github.com/\(repository)")

        // PR-F-003 基準：Issue を確認できない場合は origin へ push しない。
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == remoteHeadBefore)
    }

    @Test(arguments: ["abc", "0", "-1"])
    func rejectsInvalidIssueNumber(_ rawIssueNumber: String) throws {
        let container = try makeTestProjectContainer(projectName: projectName, gitURL: "https://github.com/\(repository).git")
        var queriedGH = false

        // PR-F-027 基準：不正な Issue 番号は gh を呼ばずエラーになる。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: rawIssueNumber,
                makeContainer: { container },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(error == .invalidIssueNumber(rawIssueNumber))
        #expect(error?.errorDescription?.contains(rawIssueNumber) == true)
        #expect(!queriedGH)
    }

    @Test(arguments: [nil as String?, "", "   "])
    func rejectsMissingGitURL(_ gitURL: String?) throws {
        let container = try makeTestProjectContainer(projectName: projectName, gitURL: gitURL)
        var queriedGH = false

        // PR-F-027 基準：GitURL 未設定の Project は gh を呼ばずエラーになる。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
            )
        }
        #expect(error == .missingGitURL(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
        #expect(!queriedGH)
    }

    @Test func prefersLocalHostWhenRemoteSharesProjectName() throws {
        let container = try makeTestWorkspaceContainer()
        let localHost = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
        let remoteHost = try HostStore(context: container.mainContext).addRemote(
            name: "remote", basePath: "/remote/workspace", hostname: "example.internal", user: "dev", identityFile: ""
        )
        let store = ProjectStore(context: container.mainContext)
        _ = try store.add(name: projectName, gitURL: "https://github.com/remote-owner/remote-repo.git", host: remoteHost)
        _ = try store.add(name: projectName, gitURL: "https://github.com/\(repository).git", host: localHost)
        var arguments: [String] = []

        // PR-F-027 基準：LocalHost と RemoteHost に同名 Project がある場合は LocalHost 側を対象にする。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: missingIssueGH { arguments = $0 }
            )
        }
        #expect(error == .issueNotFound(173))
        #expect(optionValue("--repo", in: arguments) == "github.com/\(repository)")
    }

    // PR-F-004：対象の worktree に未コミットの変更や未追跡ファイルがあれば、push 前にエラー。
    @Test(arguments: [DirtyWorktreeState.modified, .staged, .untracked])
    private func rejectsDirtyWorktree(_ state: DirtyWorktreeState) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        let remoteHeadBefore = try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
        try fixture.addCommit("change.txt", content: "committed", message: "feat:change", in: worktree.url)

        switch state {
        case .modified:
            try Data("modified".utf8).write(to: worktree.url.appendingPathComponent("README.md"))
        case .staged:
            try Data("staged".utf8).write(to: worktree.url.appendingPathComponent("staged.txt"))
            try GitCommand.run(["add", "staged.txt"], at: worktree.url.path)
        case .untracked:
            try Data("untracked".utf8).write(to: worktree.url.appendingPathComponent("untracked.txt"))
        }

        var calledPRCreate = false
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: issueOnlyGH { calledPRCreate = true }
            )
        }

        // PR-F-004 基準：対象 worktree に未コミット変更や未追跡ファイルがある旨のエラーになり、push も PR 作成も行わない。
        #expect(error == .dirtyWorktree(worktree.url.path))
        #expect(error?.errorDescription?.contains(worktree.url.path) == true)
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == remoteHeadBefore)
        #expect(!calledPRCreate)
    }

    // PR-F-005：ローカル `main` のコミットが `origin/main` に未反映なら、Issue ブランチの push 前にエラー。
    // - 前提：親リポジトリで `git fetch origin` を実行した後、`origin/main` に含まれないコミットがローカル `main` にある。
    @Test(arguments: [MainSyncDifference.ahead, .diverged])
    func rejectsUnpushedLocalMain(_ difference: MainSyncDifference) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        let remoteHeadBefore = try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)

        if difference == .diverged {
            try fixture.addCommit("remote.txt", content: "remote", message: "chore:remote", in: fixture.seedURL)
            try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        }
        try fixture.addCommit("local-main.txt", content: "local", message: "chore:local", in: fixture.projectURL)
        let localMainBefore = try fixture.revParse("main", at: fixture.projectURL)

        var calledPRCreate = false
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: issueOnlyGH { calledPRCreate = true }
            )
        }

        // PR-F-005 基準：main と origin/main の不一致理由（ahead / diverged）が分かるエラーになり、main を変えず push もしない。
        #expect(error == .mainNotSynced(difference))
        let expectedReason = difference == .ahead ? "ahead" : "diverged"
        #expect(error?.errorDescription?.contains("main") == true)
        #expect(error?.errorDescription?.contains("origin/main") == true)
        #expect(error?.errorDescription?.contains(expectedReason) == true)
        #expect(try fixture.revParse("main", at: fixture.projectURL) == localMainBefore)
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == remoteHeadBefore)
        #expect(!calledPRCreate)
    }

    @Test func rejectsMissingWorktree() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktreeURL = fixture.worktreeURL(issueNumber: 173)
        var calledPRCreate = false
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: issueOnlyGH { calledPRCreate = true }
            )
        }

        // PR-F-028 基準：対象 worktree が存在しない場合はパスを示してエラーになり、PR 作成へ進まない。
        #expect(error == .worktreeNotFound(worktreeURL.path))
        #expect(error?.errorDescription?.contains(worktreeURL.path) == true)
        #expect(!calledPRCreate)
    }

    @Test func rejectsUnexpectedWorktreeBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        let remoteHeadBefore = try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
        try GitCommand.run(["checkout", "-q", "-b", "other-branch"], at: worktree.url.path)
        try fixture.addCommit("other.txt", content: "other", message: "feat:other", in: worktree.url)

        var calledPRCreate = false
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: issueOnlyGH { calledPRCreate = true }
            )
        }

        // PR-F-028 基準：worktree の現在ブランチが issue/ISSUE と異なる場合は期待と実際を示してエラーになり、push しない。
        #expect(error == .unexpectedWorktreeBranch(expected: worktree.branch, actual: "other-branch"))
        #expect(error?.errorDescription?.contains(worktree.branch) == true)
        #expect(error?.errorDescription?.contains("other-branch") == true)
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == remoteHeadBefore)
        #expect(!calledPRCreate)
    }

    private func missingIssueGH(onCall: @escaping ([String]) -> Void) -> GHCommand.Runner {
        let issueNumber = issueNumber
        return { arguments in
            onCall(arguments)
            return GHCommandResult(
                status: 1,
                standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
            )
        }
    }

    private func issueOnlyGH(onCreate: @escaping () -> Void) -> GHCommand.Runner {
        let issueTitle = issueTitle
        let repository = repository
        return { arguments in
            if arguments.starts(with: ["issue", "view"]) {
                return GHCommandResult(status: 0, standardOutput: #"{"number":173,"title":"\#(issueTitle)"}"#)
            }
            if arguments.starts(with: ["pr", "create"]) { onCreate() }
            return GHCommandResult(status: 0, standardOutput: "https://github.com/\(repository)/pull/299\n")
        }
    }

    private func optionValue(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}

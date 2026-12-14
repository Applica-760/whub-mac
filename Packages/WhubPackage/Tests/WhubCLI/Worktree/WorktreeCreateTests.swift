import Foundation
import SwiftData
import Testing
@testable import WhubCLI
import WhubCore

// エラー時は理由を標準エラーに出して `exit 1`（CLI入口の結合テストは WhubCLIIntegrationTests）。
@Suite @MainActor struct WorktreeCreateTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "170"

    // WT-F-002：Whub に未登録の Project 名なら、作成前にエラー。
    @Test func rejectsUnregisteredProject() throws {
        let container = try makeTestWorkspaceContainer()
        var queriedIssue = false

        // WT-F-002 基準：未登録のProject名と理由が分かるエラーになる。
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { _ in
                    queriedIssue = true
                    return GHCommandResult(status: 0)
                }
            )
        }
        #expect(error == .projectNotFound(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
        #expect(error?.errorDescription?.contains("Project was not found") == true)

        // WT-F-002 基準：Issueを問い合わせない。
        #expect(!queriedIssue)
    }

    // WT-F-003：Project の GitURL から指定の Issue を確認できなければ、作成前にエラー。
    // 未検証：認証や通信の失敗で Issue を確認できない場合。
    @Test func rejectsMissingIssueInProjectRepository() throws {
        let container = try makeTestWorkspaceContainer()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }

        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: base.path)
        let repositoryURL = "https://github.com/\(repository)"
        let project = try ProjectStore(context: container.mainContext).add(
            name: projectName,
            gitURL: repositoryURL + ".git",
            host: host
        )
        var arguments: [String] = []

        // WT-F-003 基準：エラー内容に `Issue was not found: <番号>` が出る。
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { passed in
                    arguments = passed
                    return GHCommandResult(
                        status: 1,
                        standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
                    )
                }
            )
        }
        #expect(error == .issueNotFound(170))
        #expect(error?.errorDescription?.contains("Issue was not found: \(issueNumber)") == true)

        // WT-F-003 基準：登録済みのGitURLが示すリポジトリと、指定のIssue番号を問い合わせに使う。
        let issueURL = "\(repositoryURL)/issues/\(issueNumber)"
        let usesRepositoryOption = arguments.contains(issueNumber) && arguments.contains {
            $0 == repository || $0 == "github.com/\(repository)" || $0.hasSuffix("=\(repository)")
        }
        #expect(arguments.contains(issueURL) || arguments.contains("repos/\(repository)/issues/\(issueNumber)") || usesRepositoryOption)

        // WT-F-003 基準：Issueを確認できないProjectのworktreeが作られない。
        #expect(!FileManager.default.fileExists(atPath: project.worktreePath(issueNumber: 170)))
    }

    // WT-F-004：`git fetch origin` 後に `main` と `origin/main` が一致しなければ、作成前にエラー。
    @Test(arguments: [MainSyncDifference.behind, .ahead, .diverged])
    func rejectsUnsyncedMain(_ difference: MainSyncDifference) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        if difference == .behind || difference == .diverged {
            try fixture.addCommit("remote.txt", content: "remote", message: "remote", in: fixture.seedURL)
            try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        }
        if difference == .ahead || difference == .diverged {
            try fixture.addCommit("local.txt", content: "local", message: "local", in: fixture.projectURL)
        }
        let headBefore = try fixture.revParse("main", at: fixture.projectURL)

        // WT-F-004 基準：main と origin/main の不一致理由（behind / ahead / diverged）が分かるエラーになる。
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: { _ in GHCommandResult(status: 0) }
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

        // WT-F-004 基準：親リポジトリの main を変更せず、worktree が作られない。
        #expect(try fixture.revParse("main", at: fixture.projectURL) == headBefore)
        #expect(!FileManager.default.fileExists(atPath: fixture.worktreeURL(issueNumber: 170).path))
    }

    // WT-F-001：`whub wt create "Project名" "Issue番号"` で worktree を作成し、Issue 紐づけと push まで完了できる。
    // 未検証：push 後に追跡先不一致や `ahead` が残る異常系。
    @Test func createsWorktreeLinksIssueAndPushesBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktreeURL = fixture.worktreeURL(issueNumber: 170)
        let mainCommit = try fixture.revParse("main", at: fixture.projectURL)
        let branchName = "issue/\(issueNumber)"

        var ghCalls: [[String]] = []
        var worktreeExistedAtDevelop = false
        var remoteBranchExistedAtDevelop = true
        var remoteBranchExistedAtList = true

        try WorktreeCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: { arguments in
                ghCalls.append(arguments)
                if arguments.starts(with: ["issue", "view"]) {
                    return GHCommandResult(status: 0)
                }
                if arguments.starts(with: ["issue", "develop"]), arguments.contains("--list") {
                    remoteBranchExistedAtList = fixture.remoteBranchExists(branchName)
                    return GHCommandResult(
                        status: 0,
                        standardOutput: "\(branchName)\thttps://github.com/\(repository)/tree/\(branchName)\n"
                    )
                }
                if arguments.starts(with: ["issue", "develop"]) {
                    worktreeExistedAtDevelop = FileManager.default.fileExists(atPath: worktreeURL.path)
                    remoteBranchExistedAtDevelop = fixture.remoteBranchExists(branchName)
                    return GHCommandResult(status: 0)
                }
                return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
            }
        )

        // WT-F-001 基準：規約どおりのパスに、main と同じコミットの issue/ISSUE ブランチで worktree が作られる。
        #expect(FileManager.default.fileExists(atPath: worktreeURL.path))
        let currentBranch = try GitCommand.run(["branch", "--show-current"], at: worktreeURL.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(currentBranch == branchName)
        #expect(try fixture.revParse("HEAD", at: worktreeURL) == mainCommit)
        let worktreeList = try GitCommand.run(["worktree", "list", "--porcelain"], at: fixture.projectURL.path)
        let resolvedWorktreePath = try #require(realpath(worktreeURL.path, nil))
        defer { free(resolvedWorktreePath) }
        #expect(worktreeList.contains("worktree \(String(cString: resolvedWorktreePath))"))

        // WT-F-001 基準：worktree 作成後、最初の push 前に gh issue develop で main 基点の issue/ISSUE を作成する。
        let developIndex = try #require(ghCalls.firstIndex { $0.starts(with: ["issue", "develop"]) && !$0.contains("--list") })
        let developCall = ghCalls[developIndex]
        #expect(worktreeExistedAtDevelop)
        #expect(!remoteBranchExistedAtDevelop)
        #expect(developCall.contains(issueNumber))
        #expect(developCall.contains("--base") && developCall.contains("main"))
        #expect(developCall.contains("--name") && developCall.contains(branchName))
        #expect(developCall.contains { $0 == repository || $0 == "github.com/\(repository)" || $0.hasSuffix("=\(repository)") })

        // WT-F-001 基準：develop 実行後かつ push 前に gh issue develop --list で対象リポジトリの紐づけを確認する。
        let listIndex = try #require(ghCalls.firstIndex { $0.starts(with: ["issue", "develop"]) && $0.contains("--list") })
        let listCall = ghCalls[listIndex]
        #expect(listIndex > developIndex)
        #expect(!remoteBranchExistedAtList)
        #expect(listCall.contains(issueNumber))
        #expect(listCall.contains { $0 == repository || $0 == "github.com/\(repository)" || $0.hasSuffix("=\(repository)") })

        // WT-F-001 基準：紐づけ確認後に origin へ issue/ISSUE が push される。
        #expect(try fixture.revParse("refs/heads/\(branchName)", at: fixture.originURL) == mainCommit)

        // WT-F-001 基準：作成した worktree の追跡先が origin/issue/ISSUE で、ahead がない。
        let status = try GitCommand.run(["status", "--short", "--branch"], at: worktreeURL.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(status.hasPrefix("## \(branchName)...origin/\(branchName)"))
        #expect(!status.contains("ahead"))
    }

    // WT-F-007：`gh issue develop ISSUE --list` で対象リポジトリの `issue/ISSUE` 紐づけを確認できなければ、push 前にエラー。
    @Test(arguments: [
        "",
        "issue/170\thttps://github.com/other-owner/other-repo/tree/issue/170\n",
    ])
    func rejectsPushWhenIssueBranchLinkIsNotConfirmed(_ listOutput: String) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let branchName = "issue/\(issueNumber)"

        // WT-F-007 基準：対象リポジトリの issue/ISSUE と Issue の紐づけを確認できないエラーになる。
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: { arguments in
                    if arguments.starts(with: ["issue", "develop"]), arguments.contains("--list") {
                        return GHCommandResult(status: 0, standardOutput: listOutput)
                    }
                    return GHCommandResult(status: 0)
                }
            )
        }
        #expect(error == .issueBranchNotLinked(issueNumber: 170, branch: branchName))
        #expect(error?.errorDescription?.contains(branchName) == true)
        #expect(error?.errorDescription?.contains(issueNumber) == true)

        // WT-F-007 基準：origin へ issue/ISSUE を push しない。
        #expect(!fixture.remoteBranchExists(branchName))
    }

    // WT-F-023：Issue 番号が不正、または対象 Project の登録情報（`gitURL` 未設定・非ローカル Host のみ）が実行条件を満たさなければ、作成前に理由を示してエラー（LocalHost と RemoteHost に同名がある場合は LocalHost を対象とする）。
    @Test func rejectsInvalidInputAndProjectConfiguration() throws {
        let validGitURL = "https://github.com/\(repository).git"

        // WT-F-023 基準：不正な Issue 番号は gh を呼ばずエラーになる。
        for rawIssueNumber in ["abc", "0", "-1"] {
            let container = try makeTestWorkspaceContainer()
            let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
            _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: validGitURL, host: host)
            var queriedGH = false
            let error = #expect(throws: WorktreeCreateError.self) {
                try WorktreeCreate.run(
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

        // WT-F-023 基準：GitURL 未設定の Project は gh を呼ばずエラーになる。
        for gitURL in [nil as String?, "", "   "] {
            let container = try makeTestWorkspaceContainer()
            let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
            _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: gitURL, host: host)
            var queriedGH = false
            let error = #expect(throws: WorktreeCreateError.self) {
                try WorktreeCreate.run(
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

        // WT-F-023 基準：LocalHost と RemoteHost に同名 Project がある場合は LocalHost 側を対象にする。
        do {
            let container = try makeTestWorkspaceContainer()
            let localHost = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
            let remoteHost = try HostStore(context: container.mainContext).addRemote(
                name: "remote", basePath: "/remote/workspace", hostname: "example.internal", user: "dev", identityFile: ""
            )
            let store = ProjectStore(context: container.mainContext)
            _ = try store.add(name: projectName, gitURL: "https://github.com/remote-owner/remote-repo.git", host: remoteHost)
            _ = try store.add(name: projectName, gitURL: validGitURL, host: localHost)
            var arguments: [String] = []
            let error = #expect(throws: WorktreeCreateError.self) {
                try WorktreeCreate.run(
                    projectName: projectName,
                    issueNumber: issueNumber,
                    makeContainer: { container },
                    runGH: { passed in
                        arguments = passed
                        return GHCommandResult(
                            status: 1,
                            standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
                        )
                    }
                )
            }
            #expect(error == .issueNotFound(170))
            #expect(arguments.contains { $0.contains(repository) })
        }

        // WT-F-023 基準：RemoteHost の Project はローカル実行不可として gh を呼ばずエラーになる。
        do {
            let container = try makeTestWorkspaceContainer()
            let remoteHost = try HostStore(context: container.mainContext).addRemote(
                name: "remote", basePath: "/remote/workspace", hostname: "example.internal", user: "dev", identityFile: ""
            )
            _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: validGitURL, host: remoteHost)
            var queriedGH = false
            let error = #expect(throws: WorktreeCreateError.self) {
                try WorktreeCreate.run(
                    projectName: projectName,
                    issueNumber: issueNumber,
                    makeContainer: { container },
                    runGH: { _ in queriedGH = true; return GHCommandResult(status: 0) }
                )
            }
            #expect(error == .remoteHostUnsupported(projectName, host: "remote"))
            #expect(error?.errorDescription?.contains(projectName) == true)
            #expect(error?.errorDescription?.contains("remote") == true)
            #expect(!queriedGH)
        }
    }

    // WT-F-024：規約パスに既存のディレクトリや worktree があればエラーになり、既存のファイルはそのまま残る。
    @Test(arguments: [true, false])
    func rejectsExistingWorktreePath(_ isExistingWorktree: Bool) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let branchName = "issue/\(issueNumber)"
        let worktreeURL = fixture.worktreeURL(issueNumber: 170)

        if isExistingWorktree {
            try fixture.addWorktree(issueNumber: 170)
        } else {
            try FileManager.default.createDirectory(at: worktreeURL, withIntermediateDirectories: true)
        }
        let markerFile = worktreeURL.appendingPathComponent("marker.txt")
        try Data("keep".utf8).write(to: markerFile)

        var developCalled = false
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: { arguments in
                    if arguments.starts(with: ["issue", "develop"]) { developCalled = true }
                    return GHCommandResult(status: 0)
                }
            )
        }
        #expect(error == .worktreePathAlreadyExists(worktreeURL.path))
        #expect(error?.errorDescription?.contains(worktreeURL.path) == true)
        #expect(try String(contentsOf: markerFile, encoding: .utf8) == "keep")
        #expect(!developCalled)
        #expect(!fixture.remoteBranchExists(branchName))
    }

    // WT-F-024：ローカルの issue/ISSUE ブランチがすでにあればエラーになり、worktree は作られない。
    @Test func rejectsExistingLocalBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let branchName = "issue/\(issueNumber)"
        let worktreeURL = fixture.worktreeURL(issueNumber: 170)

        try GitCommand.run(["checkout", "-q", "-b", branchName], at: fixture.projectURL.path)
        try fixture.addCommit("local-work.txt", content: "local", message: "local", in: fixture.projectURL)
        let existingCommit = try fixture.revParse(branchName, at: fixture.projectURL)
        try GitCommand.run(["checkout", "-q", "main"], at: fixture.projectURL.path)

        var developCalled = false
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: { arguments in
                    if arguments.starts(with: ["issue", "develop"]) { developCalled = true }
                    return GHCommandResult(status: 0)
                }
            )
        }
        #expect(error == .localBranchAlreadyExists(branchName))
        #expect(error?.errorDescription?.contains(branchName) == true)
        #expect(try fixture.revParse(branchName, at: fixture.projectURL) == existingCommit)
        #expect(!FileManager.default.fileExists(atPath: worktreeURL.path))
        #expect(!developCalled)
        #expect(!fixture.remoteBranchExists(branchName))
    }

    // WT-F-024：リモートの origin/issue/ISSUE ブランチがすでにあればエラーになり、worktree は作られない。
    @Test func rejectsExistingRemoteBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let branchName = "issue/\(issueNumber)"
        let worktreeURL = fixture.worktreeURL(issueNumber: 170)

        try GitCommand.run(["checkout", "-q", "-b", branchName], at: fixture.seedURL.path)
        try fixture.addCommit("remote-work.txt", content: "remote", message: "remote", in: fixture.seedURL)
        try GitCommand.run(["push", "-q", "origin", branchName], at: fixture.seedURL.path)
        let existingRemoteCommit = try fixture.revParse("refs/heads/\(branchName)", at: fixture.originURL)

        var developCalled = false
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: { arguments in
                    if arguments.starts(with: ["issue", "develop"]) { developCalled = true }
                    return GHCommandResult(status: 0)
                }
            )
        }
        #expect(error == .remoteBranchAlreadyExists(branchName))
        #expect(error?.errorDescription?.contains("origin/\(branchName)") == true)
        #expect(try fixture.revParse("refs/heads/\(branchName)", at: fixture.originURL) == existingRemoteCommit)
        #expect(!FileManager.default.fileExists(atPath: worktreeURL.path))
        #expect(!developCalled)
    }
}

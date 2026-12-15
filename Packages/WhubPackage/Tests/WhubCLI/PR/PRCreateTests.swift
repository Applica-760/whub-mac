import Foundation
import Testing
@testable import WhubCLI
import WhubCore

// エラー時は理由を標準エラーに出して `exit 1`（CLI入口の結合テストは WhubCLIIntegrationTests）。
//
// PR-F-001：`whub pr create "Project名" "Issue番号"` で PR の作成を開始できる。
// - 対応テスト：`pushesBranchAndCreatesPRWithIssueTitleAndClosesBody()`、`createsPRWhenOriginMainIsAheadOfIssueBranch()`、`returnsPRURLWithoutWaitingWhileCIIsInProgress()`
// PR-F-027：Issue 番号が不正、または対象 Project の `gitURL` が未設定なら、push 前に理由を示してエラー（LocalHost と RemoteHost に同名がある場合は LocalHost を対象とする）。
// - 対応テスト：`rejectsInvalidIssueNumber(_:)`、`rejectsMissingGitURL(_:)`、`prefersLocalHostWhenRemoteSharesProjectName()`
//
// 未作成の要求：
// PR-F-004：対象の worktree に未コミットの変更や未追跡ファイルがあれば、push 前にエラー。
// PR-F-005：ローカル `main` のコミットが `origin/main` に未反映なら、Issue ブランチの push 前にエラー。
// - 前提：親リポジトリで `git fetch origin` を実行した後、`origin/main` に含まれないコミットがローカル `main` にある。
// PR-F-008：同じブランチから `main` へのオープン中の PR があり、形式が期待どおりなら更新する。形式が異なる場合はエラー停止する。
// PR-F-010：マージコンフリクトの警告（`warning:`）を標準エラーに、PR の URL を標準出力に出して `exit 0`。
// - 前提：PR 作成直後に取得した GitHub の `mergeable` が `CONFLICTING` である。
// 未作成：PR-F-004、PR-F-005、PR-F-008、PR-F-010
@Suite @MainActor struct PRCreateTests {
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
                runGH: { _ in
                    queriedGH = true
                    return GHCommandResult(status: 0)
                }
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
                runGH: { passed in
                    arguments = passed
                    return GHCommandResult(
                        status: 1,
                        standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
                    )
                }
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
        let container = try makeTestWorkspaceContainer()
        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
        _ = try ProjectStore(context: container.mainContext).add(
            name: projectName,
            gitURL: "https://github.com/\(repository).git",
            host: host
        )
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
        let container = try makeTestWorkspaceContainer()
        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: "/fixture-workspace")
        _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: gitURL, host: host)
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
                runGH: { passed in
                    arguments = passed
                    return GHCommandResult(
                        status: 1,
                        standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
                    )
                }
            )
        }
        #expect(error == .issueNotFound(173))
        #expect(optionValue("--repo", in: arguments) == "github.com/\(repository)")
    }

    @Test func pushesBranchAndCreatesPRWithIssueTitleAndClosesBody() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("change.txt", content: "updated", message: "feat:change", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/200"

        var ghCalls: [[String]] = []
        var remoteHeadAtCreate: String?

        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: { arguments in
                ghCalls.append(arguments)
                if arguments.starts(with: ["issue", "view"]) {
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"number":173,"title":"\#(issueTitle)"}"#
                    )
                }
                if arguments.starts(with: ["pr", "create"]) {
                    remoteHeadAtCreate = try? fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
                    return GHCommandResult(status: 0, standardOutput: "\(expectedURL)\n")
                }
                if arguments.starts(with: ["pr", "view"]) {
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"url":"\#(expectedURL)","mergeable":"MERGEABLE","statusCheckRollup":[]}"#
                    )
                }
                return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
            }
        )

        // PR-F-006 基準：対象の worktree から origin へ issue/ISSUE の最新コミットが push される。
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == worktreeHead)

        // PR-F-007 基準：push 成功後に、対象リポジトリで issue/ISSUE から main への PR を作成する。
        let createCall = try #require(ghCalls.first { $0.starts(with: ["pr", "create"]) })
        #expect(remoteHeadAtCreate == worktreeHead)
        #expect(optionValue("--repo", in: createCall) == "github.com/\(repository)")
        #expect(optionValue("--base", in: createCall) == "main")
        #expect(optionValue("--head", in: createCall) == worktree.branch)

        // PR-F-026 基準：PR のタイトルは Issue のタイトル、本文は `Closes #ISSUE` を指定する。
        #expect(optionValue("--title", in: createCall) == issueTitle)
        #expect(optionValue("--body", in: createCall) == "Closes #\(issueNumber)")

        // PR-F-001 基準：作成した PR の URL を返し、コンフリクト警告はない。
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    // PR-F-009：公開済みの `main` が Issue ブランチより先に進んでいても、PR を作成できる。
    @Test func createsPRWhenOriginMainIsAheadOfIssueBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("main-advance.txt", content: "ahead", message: "chore:advance main", in: fixture.seedURL)
        try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        let localMainBefore = try fixture.revParse("main", at: fixture.projectURL)

        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/201"

        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: { arguments in
                if arguments.starts(with: ["issue", "view"]) {
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"number":173,"title":"\#(issueTitle)"}"#
                    )
                }
                if arguments.starts(with: ["pr", "create"]) {
                    return GHCommandResult(status: 0, standardOutput: "\(expectedURL)\n")
                }
                if arguments.starts(with: ["pr", "view"]) {
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"url":"\#(expectedURL)","mergeable":"MERGEABLE","statusCheckRollup":[]}"#
                    )
                }
                return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
            }
        )

        // PR-F-009 基準：親リポジトリのローカル main を変更せず、Issue ブランチの push と PR 作成が完了する。
        #expect(try fixture.revParse("main", at: fixture.projectURL) == localMainBefore)
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == worktreeHead)
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    // PR-F-011：CI が実行中でも、PR の URL を返して終了する。
    @Test func returnsPRURLWithoutWaitingWhileCIIsInProgress() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("ci.txt", content: "ci", message: "feat:ci", in: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/202"
        var prViewCount = 0

        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: { arguments in
                if arguments.starts(with: ["issue", "view"]) {
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"number":173,"title":"\#(issueTitle)"}"#
                    )
                }
                if arguments.starts(with: ["pr", "create"]) {
                    return GHCommandResult(status: 0, standardOutput: "\(expectedURL)\n")
                }
                if arguments.starts(with: ["pr", "view"]) {
                    prViewCount += 1
                    return GHCommandResult(
                        status: 0,
                        standardOutput: #"{"url":"\#(expectedURL)","mergeable":"UNKNOWN","statusCheckRollup":[{"name":"CI","status":"IN_PROGRESS","conclusion":""}]}"#
                    )
                }
                return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
            }
        )

        // PR-F-011 基準：CI が進行中でも待機や再問い合わせをせず、PR の URL を返して終了する。
        #expect(prViewCount == 1)
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    private func optionValue(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}

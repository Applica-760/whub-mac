import Foundation
import Testing
@testable import WhubCLI

// エラー時は理由を標準エラーに出して `exit 1`（CLI入口の結合テストは WhubCLIIntegrationTests）。
// PR-F-001：`whub pr create "Project名" "Issue番号"` で PR の作成を開始できる。
// - 対応テスト：`pushesBranchAndCreatesPRWithIssueTitleAndClosesBody()`、`createsPRWhenOriginMainIsAheadOfIssueBranch()`、`returnsPRURLWithoutWaitingWhileCIIsInProgress()`
// 未作成：PR-F-002（未登録 Project）、PR-F-003（Issue 未確認）、PR-F-004（worktree 未コミット変更・未追跡ファイル）、PR-F-005（ローカル main の未反映コミット）、PR-F-008（既存オープン PR の形式一致更新と不一致エラー）、PR-F-010（CONFLICTING 警告出力）
@Suite @MainActor struct PRCreateTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "173"
    private let issueTitle = "CLI：whub pr create を実装する"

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

import Foundation
import SwiftData
import Testing
@testable import WhubCLI
import WhubCore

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
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }

        try addTestCommit("change.txt", content: "updated", message: "feat:change", in: fixture.worktreeURL)
        let worktreeHead = try headCommit(at: fixture.worktreeURL)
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
                    remoteHeadAtCreate = try? self.revParse("refs/heads/\(fixture.branch)", at: fixture.originURL)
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
        #expect(try revParse("refs/heads/\(fixture.branch)", at: fixture.originURL) == worktreeHead)

        // PR-F-007 基準：push 成功後に、対象リポジトリで issue/ISSUE から main への PR を作成する。
        let createCall = try #require(ghCalls.first { $0.starts(with: ["pr", "create"]) })
        #expect(remoteHeadAtCreate == worktreeHead)
        #expect(optionValue("--repo", in: createCall) == "github.com/\(repository)")
        #expect(optionValue("--base", in: createCall) == "main")
        #expect(optionValue("--head", in: createCall) == fixture.branch)

        // PR-F-026 基準：PR のタイトルは Issue のタイトル、本文は `Closes #ISSUE` を指定する。
        #expect(optionValue("--title", in: createCall) == issueTitle)
        #expect(optionValue("--body", in: createCall) == "Closes #\(issueNumber)")

        // PR-F-001 基準：作成した PR の URL を返し、コンフリクト警告はない。
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    // PR-F-009：公開済みの `main` が Issue ブランチより先に進んでいても、PR を作成できる。
    @Test func createsPRWhenOriginMainIsAheadOfIssueBranch() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }

        try addTestCommit("main-advance.txt", content: "ahead", message: "chore:advance main", in: fixture.seedURL)
        try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        let localMainBefore = try revParse("main", at: fixture.projectURL)

        try addTestCommit("feature.txt", content: "feature", message: "feat:feature", in: fixture.worktreeURL)
        let worktreeHead = try headCommit(at: fixture.worktreeURL)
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
        #expect(try revParse("main", at: fixture.projectURL) == localMainBefore)
        #expect(try revParse("refs/heads/\(fixture.branch)", at: fixture.originURL) == worktreeHead)
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    // PR-F-011：CI が実行中でも、PR の URL を返して終了する。
    @Test func returnsPRURLWithoutWaitingWhileCIIsInProgress() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }

        try addTestCommit("ci.txt", content: "ci", message: "feat:ci", in: fixture.worktreeURL)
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

    private struct Fixture {
        let container: ModelContainer
        let base: URL
        let originURL: URL
        let seedURL: URL
        let projectURL: URL
        let worktreeURL: URL
        let branch: String
    }

    private func makeFixture() throws -> Fixture {
        let container = try ModelContainer(
            for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.autosaveEnabled = false

        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: base.path)
        let project = try ProjectStore(context: container.mainContext).add(
            name: projectName,
            gitURL: "https://github.com/\(repository).git",
            host: host
        )
        let projectURL = URL(fileURLWithPath: project.path)
        let worktreeURL = URL(fileURLWithPath: project.worktreePath(issueNumber: 173))
        let branch = "issue/\(issueNumber)"

        let originURL = base.appendingPathComponent("origin.git")
        let seedURL = base.appendingPathComponent("seed")
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: seedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try GitCommand.run(["init", "--bare", "-q", "-b", "main"], at: originURL.path)
        try GitCommand.run(["init", "-q", "-b", "main"], at: seedURL.path)
        try configureTestRepository(at: seedURL)
        try GitCommand.run(["remote", "add", "origin", originURL.path], at: seedURL.path)
        try addTestCommit("README.md", content: "initial", message: "initial", in: seedURL)
        try GitCommand.run(["push", "-q", "-u", "origin", "main"], at: seedURL.path)

        try GitCommand.run(["clone", "-q", originURL.path, projectURL.path], at: base.path)
        try configureTestRepository(at: projectURL)
        try GitCommand.run(["worktree", "add", "-b", branch, worktreeURL.path, "main"], at: projectURL.path)
        try GitCommand.run(["push", "-q", "-u", "origin", branch], at: worktreeURL.path)

        return Fixture(
            container: container,
            base: base,
            originURL: originURL,
            seedURL: seedURL,
            projectURL: projectURL,
            worktreeURL: worktreeURL,
            branch: branch
        )
    }

    private func configureTestRepository(at directory: URL) throws {
        try GitCommand.run(["config", "user.name", "Test"], at: directory.path)
        try GitCommand.run(["config", "user.email", "test@example.invalid"], at: directory.path)
        try GitCommand.run(["config", "commit.gpgsign", "false"], at: directory.path)
        try GitCommand.run(["config", "core.hooksPath", "/dev/null"], at: directory.path)
    }

    private func addTestCommit(_ file: String, content: String, message: String, in directory: URL) throws {
        try Data(content.utf8).write(to: directory.appendingPathComponent(file))
        try GitCommand.run(["add", file], at: directory.path)
        try GitCommand.run(["commit", "-q", "-m", message], at: directory.path)
    }

    private func headCommit(at directory: URL) throws -> String {
        try revParse("HEAD", at: directory)
    }

    private func revParse(_ ref: String, at directory: URL) throws -> String {
        try GitCommand.run(["rev-parse", "--verify", ref], at: directory.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func optionValue(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}

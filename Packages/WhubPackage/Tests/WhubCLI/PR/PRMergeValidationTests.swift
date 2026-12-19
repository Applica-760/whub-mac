import Foundation
import Testing
@testable import WhubCLI
import WhubCore

// PR マージ前の副作用抑制テスト（Project 解決は WhubCoreTests/ProjectTests、Issue 番号・gh 確認は GHCommandTests へ集約）。
@Suite @MainActor struct PRMergeValidationTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"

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
}

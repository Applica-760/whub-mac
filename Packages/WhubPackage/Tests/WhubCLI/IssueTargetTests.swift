import Foundation
import Testing
@testable import WhubCLI
import WhubCore

// CLI 共通の Project・入力設定・Issue 解決の境界値検証（PR-F-013・PR-F-014・PR-F-029 の詳細ケースを集約）。
@Suite @MainActor struct IssueTargetTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "182"

    @Test func resolvesLocalProjectAndIssueTarget() throws {
        let container = try makeTestProjectContainer(
            projectName: projectName,
            gitURL: "https://github.com/\(repository).git",
            basePath: "/fixture-workspace"
        )
        let target = try IssueTarget.resolve(
            projectName: projectName,
            issueNumber: issueNumber,
            store: ProjectStore(context: container.mainContext)
        )

        #expect(target == IssueTarget(
            issueNumber: 182,
            repository: "github.com/\(repository)",
            projectPath: "/fixture-workspace/projects/\(projectName)",
            worktreePath: "/fixture-workspace/worktrees/\(projectName)-182",
            branch: "issue/182"
        ))
    }

    @Test func rejectsUnregisteredProject() throws {
        let container = try makeTestWorkspaceContainer()

        // PR-F-013 基準：未登録の Project 名はエラーになる。
        let error = #expect(throws: IssueTargetError.self) {
            _ = try IssueTarget.resolve(
                projectName: projectName,
                issueNumber: issueNumber,
                store: ProjectStore(context: container.mainContext)
            )
        }
        #expect(error == .projectNotFound(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
    }

    @Test(arguments: ["abc", "0", "-1"])
    func rejectsInvalidIssueNumber(_ rawIssueNumber: String) throws {
        let container = try makeTestProjectContainer(projectName: projectName, gitURL: "https://github.com/\(repository).git")

        // PR-F-029 基準：不正な Issue 番号はエラーになる。
        let error = #expect(throws: IssueTargetError.self) {
            _ = try IssueTarget.resolve(
                projectName: projectName,
                issueNumber: rawIssueNumber,
                store: ProjectStore(context: container.mainContext)
            )
        }
        #expect(error == .invalidIssueNumber(rawIssueNumber))
        #expect(error?.errorDescription?.contains(rawIssueNumber) == true)
    }

    @Test(arguments: [nil as String?, "", "   "])
    func rejectsMissingGitURL(_ gitURL: String?) throws {
        let container = try makeTestProjectContainer(projectName: projectName, gitURL: gitURL)

        // PR-F-029 基準：GitURL 未設定の Project はエラーになる。
        let error = #expect(throws: IssueTargetError.self) {
            _ = try IssueTarget.resolve(
                projectName: projectName,
                issueNumber: issueNumber,
                store: ProjectStore(context: container.mainContext)
            )
        }
        #expect(error == .missingGitURL(projectName))
        #expect(error?.errorDescription?.contains(projectName) == true)
    }

    @Test func fetchesIssueTitleAndRejectsMissingIssue() throws {
        var successArgs: [String] = []
        let title = try IssueTarget.fetchIssueTitle(182, repository: "github.com/\(repository)") { arguments in
            successArgs = arguments
            return GHCommandResult(status: 0, standardOutput: #"{"number":182,"title":"CLI：whub pr merge を実装する"}"#)
        }
        #expect(title == "CLI：whub pr merge を実装する")
        #expect(successArgs.starts(with: ["issue", "view", "182"]))
        #expect(optionValue("--repo", in: successArgs) == "github.com/\(repository)")

        // PR-F-014 基準：対象リポジトリで Issue を確認できない場合は issueNotFound になる。
        var missingArgs: [String] = []
        let error = #expect(throws: IssueTargetError.self) {
            _ = try IssueTarget.fetchIssueTitle(
                182,
                repository: "github.com/\(repository)",
                runGH: missingIssueGH(issueNumber: issueNumber) { missingArgs = $0 }
            )
        }
        #expect(error == .issueNotFound(182))
        #expect(error?.errorDescription?.contains("Issue was not found: 182") == true)
        #expect(optionValue("--repo", in: missingArgs) == "github.com/\(repository)")
    }
}

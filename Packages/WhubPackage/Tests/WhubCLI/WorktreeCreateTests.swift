import Foundation
import SwiftData
import Testing
@testable import WhubCLI
import WhubCore

// エラー時は理由を標準エラーに出して `exit 1`（CLI入口の結合テストは WhubCLIIntegrationTests）。
// WT-F-001：`whub wt create "Project名" "Issue番号"` で worktree を作成できる。
// WT-F-004：`git fetch origin` 後に `main` と `origin/main` が一致しなければ、作成前にエラー。
// WT-F-005：`main` と `origin/main` が一致したら、`main` から規約どおりのパスとブランチで worktree を作成する。
// - 操作：`git worktree add -b issue/ISSUE ../../worktrees/PROJECT-ISSUE main`
// WT-F-006：worktree 作成後、最初の push 前に `gh issue develop` で Issue に紐づくリモートブランチを作る。
// WT-F-007：`gh issue develop ISSUE --list` で、対象リポジトリの `issue/ISSUE` と Issue の紐づけを確認する。
// WT-F-008：紐づけを確認できたら、作成した worktree から `git push -u origin issue/ISSUE` を実行する。
// WT-F-009：push 後に、追跡先が `origin/issue/ISSUE` で、未送信コミットを示す `ahead` がないことを確認する。
// 未作成：WT-F-001、WT-F-004〜WT-F-009
@Suite @MainActor struct WorktreeCreateTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "170"

    // WT-F-002：Whub に未登録の Project 名なら、作成前にエラー。
    @Test func rejectsUnregisteredProject() throws {
        let container = try makeContainer()
        var queriedIssue = false

        // WT-F-002 基準：未登録のProject名と理由が分かるエラーになる。
        let error = #expect(throws: WorktreeCreateError.self) {
            try WorktreeCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { container },
                runGH: { _ in
                    queriedIssue = true
                    return (0, "")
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
    // - 前提：対象リポジトリに指定の Issue が存在しない。
    // 未検証：認証や通信の失敗で Issue を確認できない場合。
    @Test func rejectsMissingIssueInProjectRepository() throws {
        let container = try makeContainer()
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
                    return (
                        1,
                        "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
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

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(
            for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.autosaveEnabled = false
        return container
    }
}

import Foundation
import SwiftData
import Testing
import WhubCore

// エラー時は理由を標準エラーに出して `exit 1`。
// WT-F-001：`whub wt create "Project名" "Issue番号"` で worktree を作成できる。
// WT-F-004：`git fetch origin` 後に `main` と `origin/main` が一致しなければ、作成前にエラー。
// WT-F-005：`main` と `origin/main` が一致したら、`main` から規約どおりのパスとブランチで worktree を作成する。
// - 操作：`git worktree add -b issue/ISSUE ../../worktrees/PROJECT-ISSUE main`
// WT-F-006：worktree 作成後、最初の push 前に `gh issue develop` で Issue に紐づくリモートブランチを作る。
// WT-F-007：`gh issue develop ISSUE --list` で、対象リポジトリの `issue/ISSUE` と Issue の紐づけを確認する。
// WT-F-008：紐づけを確認できたら、作成した worktree から `git push -u origin issue/ISSUE` を実行する。
// WT-F-009：push 後に、追跡先が `origin/issue/ISSUE` で、未送信コミットを示す `ahead` がないことを確認する。
// 未作成：WT-F-001、WT-F-004〜WT-F-009
@Suite final class WorktreeCreateTests {
    private let home: URL
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "170"
    private var issueQuery: URL { home.appendingPathComponent("gh-arguments") }

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    // WT-F-002：Whub に未登録の Project 名なら、作成前にエラー。
    @Test func rejectsUnregisteredProject() throws {
        let result = try runCreate()

        // WT-F-002 基準：終了コードが1で、標準エラーから未登録のProject名と理由が分かる。
        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardError.contains(projectName))
        #expect(result.standardError.contains("Project was not found"))

        // WT-F-002 基準：Issueを問い合わせず、worktreeが作られない。
        #expect(!FileManager.default.fileExists(atPath: issueQuery.path))
        #expect(!worktreeExists())
    }

    // WT-F-003：Project の GitURL から指定の Issue を確認できなければ、作成前にエラー。
    // - 前提：対象リポジトリに指定の Issue が存在しない。
    // 未検証：認証や通信の失敗で Issue を確認できない場合。
    @Test @MainActor func rejectsMissingIssueInProjectRepository() throws {
        let repositoryURL = "https://github.com/\(repository)"
        try registerProject(gitURL: repositoryURL + ".git")
        let result = try runCreate()

        // WT-F-003 基準：終了コードが1で、標準エラーに `Issue was not found: <番号>` が出る。
        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardError.contains("Issue was not found: \(issueNumber)"))

        // WT-F-003 基準：登録済みのGitURLが示すリポジトリと、指定のIssue番号を問い合わせに使う。
        let arguments = if FileManager.default.fileExists(atPath: issueQuery.path) {
            try String(contentsOf: issueQuery, encoding: .utf8).split(separator: "\n").map(String.init)
        } else {
            [String]()
        }
        let issueURL = "\(repositoryURL)/issues/\(issueNumber)"
        let usesRepositoryOption = arguments.contains(issueNumber) && arguments.contains {
            $0 == repository || $0 == "github.com/\(repository)" || $0.hasSuffix("=\(repository)")
        }
        #expect(arguments.contains(issueURL) || arguments.contains("repos/\(repository)/issues/\(issueNumber)") || usesRepositoryOption)

        // WT-F-003 基準：Issueを確認できないProjectのworktreeが作られない。
        #expect(!worktreeExists())
    }

    @MainActor
    private func registerProject(gitURL: String) throws {
        let storeDirectory = home.appendingPathComponent("Library/Application Support/whub")
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(
            "WhubWorkspace",
            url: storeDirectory.appendingPathComponent("workspace.store"),
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(
            for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: configuration
        )
        let context = container.mainContext
        let host = try HostStore(context: context).addLocal(name: "local", basePath: home.path)
        let project = try ProjectStore(context: context).add(name: projectName, gitURL: gitURL, host: host)
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
    }

    private func runCreate() throws -> (exitedNormally: Bool, status: Int32, standardError: String) {
        let gh = home.appendingPathComponent("gh")
        let script = #"""
        #!/bin/sh
        printf '%s\n' "$@" > "$WHUB_TEST_ISSUE_QUERY"
        printf '%s\n' 'GraphQL: Could not resolve to an issue or pull request with the number of \#(issueNumber). (repository.issue)' >&2
        exit 1
        """#
        try script.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)

        let products = Bundle(for: WorktreeCreateTests.self).bundleURL.deletingLastPathComponent()
        let executable = products.appendingPathComponent("whub")
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "whub が見つかりません \(executable.path)")

        let process = Process()
        let stderr = Pipe()
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = ["wt", "create", projectName, issueNumber]
        process.currentDirectoryURL = home
        process.environment = [
            "CFFIXED_USER_HOME": home.path,
            "PATH": "\(home.path):/usr/bin:/bin",
            "WHUB_TEST_ISSUE_QUERY": issueQuery.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let didExit = exited.wait(timeout: .now() + .seconds(10)) == .success
        if !didExit {
            process.terminate()
            process.waitUntilExit()
        }
        try #require(didExit, "whub wt create が10秒以内に終了しませんでした")
        let errorMessage = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationReason == .exit, process.terminationStatus, errorMessage)
    }

    private func worktreeExists() -> Bool {
        let worktree = home.appendingPathComponent("worktrees/\(projectName)-\(issueNumber)")
        return FileManager.default.fileExists(atPath: worktree.path)
    }
}

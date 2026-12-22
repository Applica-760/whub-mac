import Foundation
import SwiftData
import Testing
@testable import WhubCLI
import WhubCore

@Suite final class WhubCLIIntegrationTests {
    private let home: URL
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let repoJSON = #"{"name":"fixture-repository","owner":{"login":"fixture-owner"}}"#
    private let issueNumber = "170"

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    @Test @MainActor func wtCreateLoadsWorkspaceStoreAndReportsError() throws {
        _ = try registerProject(gitURL: "https://github.com/\(repository).git")
        let result = try runWhub(
            ["wt", "create", projectName, issueNumber],
            ghScript: missingIssueScript(issueNumber: issueNumber)
        )

        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardError.contains("whub: Issue was not found: \(issueNumber)"))
    }

    // PR-F-001・PR-F-010：whub pr create で PR 作成し、CONFLICTING の場合は警告を標準エラー・URL を標準出力へ出して exit 0。
    @Test @MainActor func prCreatePrintsURLToStdoutAndConflictWarningToStderr() throws {
        let paths = try registerProject(gitURL: "https://github.com/\(repository).git", issueNumber: 173)
        try prepareWorktree(projectPath: paths.projectPath, worktreePath: paths.worktreePath, branch: "issue/173")
        let expectedURL = "https://github.com/\(repository)/pull/207"
        let ghScript = #"""
        #!/bin/sh
        case "$1 $2" in
          "issue view") printf '%s\n' '{"number":173,"title":"CLI：whub pr create を実装する"}' ;;
          "pr list") printf '%s\n' '[]' ;;
          "pr create") printf '%s\n' '\#(expectedURL)' ;;
          "pr view") printf '%s\n' '{"url":"\#(expectedURL)","mergeable":"CONFLICTING","statusCheckRollup":[]}' ;;
          *) printf 'Unexpected gh call: %s\n' "$*" >&2; exit 1 ;;
        esac
        """#

        let result = try runWhub(["pr", "create", projectName, "173"], ghScript: ghScript)

        // PR-F-010 基準：CONFLICTING の警告（warning:）を標準エラーに、PR の URL を標準出力に出して exit 0。
        #expect(result.exitedNormally && result.status == 0)
        #expect(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == expectedURL)
        #expect(result.standardError.hasPrefix("warning:"))
        #expect(result.standardError.localizedCaseInsensitiveContains("conflict"))
    }

    // PR-F-003：whub pr create でエラー時は理由を標準エラーへ出して exit 1。
    @Test @MainActor func prCreateReportsErrorToStderrAndExitsOne() throws {
        _ = try registerProject(gitURL: "https://github.com/\(repository).git")
        let result = try runWhub(
            ["pr", "create", projectName, "173"],
            ghScript: missingIssueScript(issueNumber: "173")
        )

        // PR-F-003 基準：エラー時は標準出力を出さず、理由を標準エラーに出して exit 1。
        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("whub: Issue was not found: 173"))
    }

    // PR-F-001：whub pr create に余分な引数・オプションを渡した場合は usage を標準エラーへ出して exit 2。
    @Test func prCreateRejectsExtraArgumentsWithUsage() throws {
        let result = try runWhub(["pr", "create", projectName, "173", "--draft"])

        // PR-F-001 基準：引数過不足時は標準出力を出さず、pr create の usage を標準エラーに出して exit 2。
        #expect(result.exitedNormally && result.status == 2)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("whub pr create <Project.name> <Issue.number>"))
    }

    // PR-F-012：CLI からマージと親 main の同期を実行し、標準出力なしで終了する。
    @Test @MainActor func prMergeSyncsProjectMainWithoutStdout() throws {
        let paths = try registerProject(gitURL: "https://github.com/\(repository).git", issueNumber: 182)
        try prepareWorktree(projectPath: paths.projectPath, worktreePath: paths.worktreePath, branch: "issue/182")
        try mergeBranchIntoOriginMain(worktreePath: paths.worktreePath, branch: "issue/182", message: "Merge pull request #210")

        let head = try GitCommand.run(["rev-parse", "HEAD"], at: paths.worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prURL = "https://github.com/\(repository)/pull/210"
        let ghScript = #"""
        #!/bin/sh
        case "$1 $2" in
          "issue view")
            case "$*" in
              *closedByPullRequestsReferences) printf '%s\n' '{"state":"CLOSED","closedByPullRequestsReferences":[{"number":210,"repository":\#(repoJSON)}]}' ;;
              *) printf '%s\n' '{"number":182,"title":"Merge feature"}' ;;
            esac ;;
          "pr list") printf '%s\n' '[{"number":210,"url":"\#(prURL)","title":"Merge feature","body":"Closes #182","baseRefName":"main","headRefName":"issue/182"}]' ;;
          "pr view")
            case "$*" in
              *"--json state") printf '%s\n' '{"state":"MERGED"}' ;;
              *) printf '%s\n' '{"headRefOid":"\#(head)","mergeable":"MERGEABLE","reviewDecision":"","mergeStateStatus":"CLEAN","statusCheckRollup":[],"closingIssuesReferences":[{"number":182,"repository":\#(repoJSON)}]}' ;;
            esac ;;
          "pr merge") : > pr-merge-called ;;
          *) printf 'Unexpected gh call: %s\n' "$*" >&2; exit 1 ;;
        esac
        """#

        let result = try runWhub(["pr", "merge", projectName, "182"], ghScript: ghScript)

        try #require(result.exitedNormally && result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput.isEmpty)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("pr-merge-called").path))
        try GitCommand.run(["merge-base", "--is-ancestor", head, "main"], at: paths.projectPath)
    }

    // PR-F-012：引数過不足は使用法を標準エラーに出して exit 2。
    @Test(arguments: [[], ["182", "--merge"]])
    func prMergeRejectsMissingOrExtraArgumentsWithUsage(_ issueArguments: [String]) throws {
        let result = try runWhub(["pr", "merge", projectName] + issueArguments)

        #expect(result.exitedNormally && result.status == 2)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("whub pr merge <Project.name> <Issue.number>"))
    }

    // WT-F-010・WT-F-025：CLI から worktree とローカル・リモート両ブランチを削除し、標準出力なしで exit 0。
    @Test @MainActor func wtRemoveDeletesWorktreeAndBranchesWithoutStdout() throws {
        let paths = try registerProject(gitURL: "https://github.com/\(repository).git", issueNumber: 191)
        try prepareWorktree(projectPath: paths.projectPath, worktreePath: paths.worktreePath, branch: "issue/191")
        try mergeBranchIntoOriginMain(worktreePath: paths.worktreePath, branch: "issue/191", message: "Merge pull request #220")
        try GitCommand.run(["pull", "-q", "--ff-only", "origin", "main"], at: paths.projectPath)

        let ghScript = #"""
        #!/bin/sh
        case "$1 $2" in
          "issue view") printf '%s\n' '{"number":191,"state":"CLOSED","closedByPullRequestsReferences":[{"number":220,"repository":\#(repoJSON)}]}' ;;
          "pr view") printf '%s\n' '{"state":"MERGED","baseRefName":"main","headRefName":"issue/191"}' ;;
          *) printf 'Unexpected gh call: %s\n' "$*" >&2; exit 1 ;;
        esac
        """#

        let result = try runWhub(["wt", "rm", projectName, "191"], ghScript: ghScript)

        // WT-F-010・WT-F-025 基準：標準出力なしで exit 0 となり、worktree とローカル・リモート両ブランチが削除される。
        try #require(result.exitedNormally && result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.worktreePath))
        let worktreeList = try GitCommand.run(["worktree", "list", "--porcelain"], at: paths.projectPath)
        let resolvedWorktreePath = URL(fileURLWithPath: paths.worktreePath).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(!worktreeList.contains("worktree \(resolvedWorktreePath)"))
        #expect(try !GitCommand.refExists("refs/heads/issue/191", at: paths.projectPath))
        #expect(try !GitCommand.refExists("refs/heads/issue/191", at: home.appendingPathComponent("origin.git").path))
    }

    // WT-F-010・WT-F-012：処理失敗時は標準出力を出さず、理由を標準エラーへ出して exit 1。
    @Test @MainActor func wtRemoveReportsErrorToStderrAndExitsOne() throws {
        _ = try registerProject(gitURL: "https://github.com/\(repository).git")
        let result = try runWhub(["wt", "rm", projectName, "191"], ghScript: missingIssueScript(issueNumber: "191"))

        // WT-F-010 基準：エラー時は標準出力を出さず、理由を標準エラーに出して exit 1。
        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("whub: Issue was not found: 191"))
    }

    // WT-F-010：引数過不足やオプション指定時は usage を標準エラーに出して exit 2。
    @Test(arguments: [[], ["191", "--force"]])
    func wtRemoveRejectsMissingOrExtraArgumentsWithUsage(_ issueArguments: [String]) throws {
        let result = try runWhub(["wt", "rm", projectName] + issueArguments)

        // WT-F-010 基準：引数過不足時は標準出力を出さず、wt rm の usage を標準エラーに出して exit 2。
        #expect(result.exitedNormally && result.status == 2)
        #expect(result.standardOutput.isEmpty)
        #expect(result.standardError.contains("whub wt rm <Project.name> <Issue.number>"))
    }

    @MainActor
    @discardableResult
    private func registerProject(gitURL: String, issueNumber: Int = 170) throws -> (projectPath: String, worktreePath: String) {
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
        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: home.path)
        let project = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: gitURL, host: host)
        return (project.path, project.worktreePath(issueNumber: issueNumber))
    }

    private func prepareWorktree(projectPath: String, worktreePath: String, branch: String) throws {
        let originURL = home.appendingPathComponent("origin.git")
        let seedURL = home.appendingPathComponent("seed")
        let projectURL = URL(fileURLWithPath: projectPath)
        let worktreeURL = URL(fileURLWithPath: worktreePath)
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: seedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try GitCommand.run(["init", "--bare", "-q", "-b", "main"], at: originURL.path)
        try GitCommand.run(["init", "-q", "-b", "main"], at: seedURL.path)
        try configureGit(at: seedURL)
        try GitCommand.run(["remote", "add", "origin", originURL.path], at: seedURL.path)
        try commitFile("README.md", content: "initial", message: "initial", in: seedURL)
        try GitCommand.run(["push", "-q", "-u", "origin", "main"], at: seedURL.path)

        try GitCommand.run(["clone", "-q", originURL.path, projectURL.path], at: home.path)
        try configureGit(at: projectURL)
        try GitCommand.run(["worktree", "add", "-b", branch, worktreeURL.path, "main"], at: projectURL.path)
        try commitFile("change.txt", content: "updated", message: "feat:change", in: worktreeURL)
    }

    private func mergeBranchIntoOriginMain(worktreePath: String, branch: String, message: String) throws {
        try GitCommand.run(["push", "-q", "origin", branch], at: worktreePath)
        let seedPath = home.appendingPathComponent("seed").path
        try GitCommand.run(["fetch", "-q", "origin", branch], at: seedPath)
        try GitCommand.run(["merge", "-q", "--no-ff", "-m", message, "FETCH_HEAD"], at: seedPath)
        try GitCommand.run(["push", "-q", "origin", "main"], at: seedPath)
    }

    private func configureGit(at directory: URL) throws {
        try GitCommand.run(["config", "user.name", "Test"], at: directory.path)
        try GitCommand.run(["config", "user.email", "test@example.invalid"], at: directory.path)
        try GitCommand.run(["config", "commit.gpgsign", "false"], at: directory.path)
        try GitCommand.run(["config", "core.hooksPath", "/dev/null"], at: directory.path)
    }

    private func commitFile(_ file: String, content: String, message: String, in directory: URL) throws {
        try Data(content.utf8).write(to: directory.appendingPathComponent(file))
        try GitCommand.run(["add", file], at: directory.path)
        try GitCommand.run(["commit", "-q", "-m", message], at: directory.path)
    }

    private func missingIssueScript(issueNumber: String) -> String {
        #"""
        #!/bin/sh
        printf '%s\n' 'GraphQL: Could not resolve to an issue or pull request with the number of \#(issueNumber). (repository.issue)' >&2
        exit 1
        """#
    }

    private func runWhub(
        _ arguments: [String],
        ghScript: String? = nil
    ) throws -> (exitedNormally: Bool, status: Int32, standardOutput: String, standardError: String) {
        if let ghScript {
            let gh = home.appendingPathComponent("gh")
            try ghScript.write(to: gh, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)
        }

        let products = Bundle(for: WhubCLIIntegrationTests.self).bundleURL.deletingLastPathComponent()
        let executable = products.appendingPathComponent("whub")
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "whub が見つかりません \(executable.path)")

        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = home
        process.environment = [
            "CFFIXED_USER_HOME": home.path,
            "PATH": "\(home.path):/usr/bin:/bin",
        ]
        process.standardOutput = stdout
        process.standardError = stderr
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let didExit = exited.wait(timeout: .now() + .seconds(10)) == .success
        if !didExit {
            process.terminate()
            process.waitUntilExit()
        }
        try #require(didExit, "whub \(arguments.joined(separator: " ")) が10秒以内に終了しませんでした")
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorMessage = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationReason == .exit, process.terminationStatus, output, errorMessage)
    }
}

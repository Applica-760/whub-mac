import Foundation
import SwiftData
import WhubCore

struct PRCreateResult: Equatable {
    let url: String
    let warning: String?

    init(url: String, warning: String? = nil) {
        self.url = url
        self.warning = warning
    }
}

enum PRCreateError: LocalizedError, Equatable {
    case worktreeNotFound(String)
    case unexpectedWorktreeBranch(expected: String, actual: String)
    case dirtyWorktree(String)
    case mainNotSynced(MainSyncDifference)
    case unexpectedOpenPullRequest(url: String)
    case ghCommandFailed(String)
    case invalidGHOutput(String)

    var errorDescription: String? {
        switch self {
        case let .worktreeNotFound(path): "Worktree was not found: \(path)"
        case let .unexpectedWorktreeBranch(expected, actual): "Worktree branch mismatch: expected \(expected), got \(actual)"
        case let .dirtyWorktree(path): "Worktree has uncommitted or untracked changes: \(path)"
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case let .unexpectedOpenPullRequest(url): "Existing open pull request does not match expected format: \(url)"
        case let .ghCommandFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        }
    }
}

@MainActor
enum PRCreate {
    @discardableResult
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws -> PRCreateResult {
        let container = try makeContainer()
        let project = try ProjectStore(context: container.mainContext).localProject(named: projectName)
        let repository = try project.requireGitRepository()
        let number = try GHCommand.parseIssueNumber(issueNumber)
        let branch = project.issueBranch(issueNumber: number)
        let worktreePath = project.worktreePath(issueNumber: number)

        let title = try GHCommand.fetchIssueTitle(number, repository: repository, runGH: runGH)
        try verifyWorktreeClean(at: worktreePath, expectedBranch: branch)
        try verifyMainPushable(at: project.path)
        let existingURL = try findMatchingOpenPullRequest(
            issueNumber: number, branch: branch, repository: repository, title: title, runGH: runGH
        )
        try GitCommand.run(["push", "origin", branch], at: worktreePath)
        let pullRequestURL = try existingURL ?? createPullRequest(
            issueNumber: number, branch: branch, repository: repository, title: title, runGH: runGH
        )
        let result = try fetchPullRequestResult(pullRequestURL, repository: repository, runGH: runGH)
        if let warning = result.warning {
            FileHandle.standardError.write(Data("\(warning)\n".utf8))
        }
        FileHandle.standardOutput.write(Data("\(result.url)\n".utf8))
        return result
    }

    private static func verifyWorktreeClean(at worktreePath: String, expectedBranch: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: worktreePath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PRCreateError.worktreeNotFound(worktreePath)
        }
        let currentBranch = try GitCommand.run(["branch", "--show-current"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentBranch == expectedBranch else {
            throw PRCreateError.unexpectedWorktreeBranch(expected: expectedBranch, actual: currentBranch)
        }
        let status = try GitCommand.run(["status", "--porcelain"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status.isEmpty else {
            throw PRCreateError.dirtyWorktree(worktreePath)
        }
    }

    private static func verifyMainPushable(at projectPath: String) throws {
        if let difference = try GitCommand.mainSyncDifference(at: projectPath),
           difference == .ahead || difference == .diverged {
            throw PRCreateError.mainNotSynced(difference)
        }
    }

    private static func findMatchingOpenPullRequest(
        issueNumber: Int,
        branch: String,
        repository: String,
        title: String,
        runGH: GHCommand.Runner
    ) throws -> String? {
        let result = try runGH([
            "pr", "list",
            "--repo", repository,
            "--state", "open",
            "--head", branch,
            "--json", "url,title,body,baseRefName",
        ])
        guard result.status == 0 else {
            let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PRCreateError.ghCommandFailed(reason.isEmpty ? "gh pr list failed with status \(result.status)." : reason)
        }
        guard let items = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [[String: Any]] else {
            throw PRCreateError.invalidGHOutput("gh pr list did not return a pull request list.")
        }
        guard let openPR = items.first else { return nil }
        guard let url = openPR["url"] as? String, !url.isEmpty,
              let prTitle = openPR["title"] as? String,
              let body = openPR["body"] as? String,
              let baseRefName = openPR["baseRefName"] as? String else {
            throw PRCreateError.invalidGHOutput("gh pr list returned an incomplete pull request.")
        }
        let expectedBody = "Closes #\(issueNumber)"
        guard baseRefName == "main",
              prTitle == title,
              body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody else {
            throw PRCreateError.unexpectedOpenPullRequest(url: url)
        }
        return url
    }

    private static func createPullRequest(
        issueNumber: Int,
        branch: String,
        repository: String,
        title: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH([
            "pr", "create",
            "--repo", repository,
            "--base", "main",
            "--head", branch,
            "--title", title,
            "--body", "Closes #\(issueNumber)",
        ])
        guard result.status == 0 else {
            let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PRCreateError.ghCommandFailed(reason.isEmpty ? "gh pr create failed with status \(result.status)." : reason)
        }
        let url = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            throw PRCreateError.invalidGHOutput("gh pr create returned an empty URL.")
        }
        return url
    }

    private static func fetchPullRequestResult(
        _ url: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> PRCreateResult {
        let result = try runGH(["pr", "view", url, "--repo", repository, "--json", "url,mergeable,statusCheckRollup"])
        guard result.status == 0 else {
            let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PRCreateError.ghCommandFailed(reason.isEmpty ? "gh pr view failed with status \(result.status)." : reason)
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let resolvedURL = json["url"] as? String, !resolvedURL.isEmpty else {
            throw PRCreateError.invalidGHOutput("gh pr view did not return a URL.")
        }
        let mergeable = json["mergeable"] as? String
        let warning = mergeable == "CONFLICTING" ? "warning: Pull request has merge conflicts." : nil
        return PRCreateResult(url: resolvedURL, warning: warning)
    }
}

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
    case projectNotFound(String)
    case missingGitURL(String)
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case worktreeNotFound(String)
    case unexpectedWorktreeBranch(expected: String, actual: String)
    case dirtyWorktree(String)
    case mainNotSynced(MainSyncDifference)
    case unexpectedOpenPullRequest(url: String)
    case ghCommandFailed(String)
    case invalidGHOutput(String)

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .missingGitURL(name): "Project Git URL is not configured: \(name)"
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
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
    private struct Target {
        let issueNumber: Int
        let repository: String
        let projectPath: String
        let worktreePath: String
        let branch: String
    }

    @discardableResult
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws -> PRCreateResult {
        let container = try makeContainer()
        let target = try resolveTarget(
            projectName: projectName,
            issueNumber: issueNumber,
            store: ProjectStore(context: container.mainContext)
        )
        let title = try fetchIssueTitle(target.issueNumber, repository: target.repository, runGH: runGH)
        try verifyWorktreeClean(target)
        try verifyMainPushable(at: target.projectPath)
        let existingURL = try findMatchingOpenPullRequest(target, title: title, runGH: runGH)
        try GitCommand.run(["push", "origin", target.branch], at: target.worktreePath)
        let pullRequestURL = try existingURL ?? createPullRequest(target, title: title, runGH: runGH)
        let result = try fetchPullRequestResult(pullRequestURL, repository: target.repository, runGH: runGH)
        if let warning = result.warning {
            FileHandle.standardError.write(Data("\(warning)\n".utf8))
        }
        FileHandle.standardOutput.write(Data("\(result.url)\n".utf8))
        return result
    }

    private static func resolveTarget(
        projectName: String,
        issueNumber: String,
        store: ProjectStore
    ) throws -> Target {
        guard let project = try store.fetchProjects().first(where: { $0.name == projectName && $0.host is LocalHost }) else {
            throw PRCreateError.projectNotFound(projectName)
        }
        guard let gitURL = project.gitURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !gitURL.isEmpty else {
            throw PRCreateError.missingGitURL(projectName)
        }
        guard let number = Int(issueNumber), number > 0 else {
            throw PRCreateError.invalidIssueNumber(issueNumber)
        }
        return Target(
            issueNumber: number,
            repository: repositoryArgument(from: gitURL),
            projectPath: project.path,
            worktreePath: project.worktreePath(issueNumber: number),
            branch: "issue/\(number)"
        )
    }

    private static func repositoryArgument(from gitURL: String) -> String {
        guard let url = URL(string: gitURL), let host = url.host() else { return gitURL }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }

    private static func fetchIssueTitle(
        _ number: Int,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH(["issue", "view", String(number), "--repo", repository, "--json", "number,title"])
        guard result.status == 0 else {
            let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
                throw PRCreateError.issueNotFound(number)
            }
            throw PRCreateError.issueLookupFailed(message)
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty else {
            throw PRCreateError.invalidGHOutput("gh issue view did not return a title.")
        }
        return title
    }

    private static func verifyWorktreeClean(_ target: Target) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.worktreePath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PRCreateError.worktreeNotFound(target.worktreePath)
        }
        let currentBranch = try GitCommand.run(["branch", "--show-current"], at: target.worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentBranch == target.branch else {
            throw PRCreateError.unexpectedWorktreeBranch(expected: target.branch, actual: currentBranch)
        }
        let status = try GitCommand.run(["status", "--porcelain"], at: target.worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status.isEmpty else {
            throw PRCreateError.dirtyWorktree(target.worktreePath)
        }
    }

    private static func verifyMainPushable(at projectPath: String) throws {
        if let difference = try GitCommand.mainSyncDifference(at: projectPath),
           difference == .ahead || difference == .diverged {
            throw PRCreateError.mainNotSynced(difference)
        }
    }

    private static func findMatchingOpenPullRequest(
        _ target: Target,
        title: String,
        runGH: GHCommand.Runner
    ) throws -> String? {
        let result = try runGH([
            "pr", "list",
            "--repo", target.repository,
            "--state", "open",
            "--head", target.branch,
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
        let expectedBody = "Closes #\(target.issueNumber)"
        guard baseRefName == "main",
              prTitle == title,
              body.trimmingCharacters(in: .whitespacesAndNewlines) == expectedBody else {
            throw PRCreateError.unexpectedOpenPullRequest(url: url)
        }
        return url
    }

    private static func createPullRequest(
        _ target: Target,
        title: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH([
            "pr", "create",
            "--repo", target.repository,
            "--base", "main",
            "--head", target.branch,
            "--title", title,
            "--body", "Closes #\(target.issueNumber)",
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

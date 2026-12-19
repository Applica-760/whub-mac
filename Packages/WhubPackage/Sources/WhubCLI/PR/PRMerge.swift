import Foundation
import SwiftData
import WhubCore

enum PRMergeError: LocalizedError, Equatable {
    case worktreeNotFound(String)
    case unexpectedWorktreeBranch(expected: String, actual: String)
    case dirtyWorktree(String)
    case unexpectedProjectBranch(expected: String, actual: String)
    case dirtyProjectRepository(String)
    case mainNotSynced(MainSyncDifference)
    case headCommitMismatch(local: String, pullRequest: String)
    case openPullRequestNotFound(branch: String)
    case multipleOpenPullRequests(branch: String, count: Int)
    case unexpectedOpenPullRequest(url: String)
    case notMergeable(String)
    case reviewNotApproved(String)
    case mergeStateNotReady(String)
    case checksNotPassed(String)
    case closingIssueNotLinked(issueNumber: Int)
    case pullRequestNotMerged(state: String)
    case issueNotClosedByPullRequest(issueNumber: Int, pullRequestNumber: Int, state: String)
    case ghCommandFailed(String)
    case invalidGHOutput(String)
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .worktreeNotFound(path): "Worktree was not found: \(path)"
        case let .unexpectedWorktreeBranch(expected, actual): "Worktree branch mismatch: expected \(expected), got \(actual)"
        case let .dirtyWorktree(path): "Worktree has uncommitted or untracked changes: \(path)"
        case let .unexpectedProjectBranch(expected, actual): "Project repository branch mismatch: expected \(expected), got \(actual)"
        case let .dirtyProjectRepository(path): "Project repository has uncommitted changes: \(path)"
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case let .headCommitMismatch(local, pullRequest): "Worktree HEAD (\(local)) does not match pull request head (\(pullRequest))."
        case let .openPullRequestNotFound(branch): "Open pull request was not found for branch: \(branch)"
        case let .multipleOpenPullRequests(branch, count): "Multiple open pull requests were found for branch \(branch): \(count)"
        case let .unexpectedOpenPullRequest(url): "Existing open pull request does not match expected format: \(url)"
        case let .notMergeable(state): "Pull request is not mergeable: \(state)"
        case let .reviewNotApproved(decision): "Pull request review requirement is not satisfied: \(decision)"
        case let .mergeStateNotReady(state): "Pull request merge state is not ready: \(state)"
        case let .checksNotPassed(summary): "Pull request CI checks are not passed: \(summary)"
        case let .closingIssueNotLinked(issueNumber): "Pull request closingIssuesReferences does not include issue #\(issueNumber)."
        case let .pullRequestNotMerged(state): "Pull request was not merged: \(state)"
        case let .issueNotClosedByPullRequest(issueNumber, pullRequestNumber, state):
            "Issue #\(issueNumber) was not closed by PR #\(pullRequestNumber) (state: \(state))."
        case let .ghCommandFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        case let .verificationFailed(reason): reason
        }
    }
}

@MainActor
enum PRMerge {
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws {
        let container = try makeContainer()
        let project = try ProjectStore(context: container.mainContext).localProject(named: projectName)
        let repository = try project.requireGitRepository()
        let number = try GHCommand.parseIssueNumber(issueNumber)
        let branch = project.issueBranch(issueNumber: number)
        let worktreePath = project.worktreePath(issueNumber: number)

        _ = try GHCommand.fetchIssueTitle(number, repository: repository, runGH: runGH)
        let worktreeHead = try verifyWorktreeClean(at: worktreePath, expectedBranch: branch)
        try verifyProjectMainReady(at: project.path)
        let prNumber = try findOpenPullRequestNumber(branch: branch, repository: repository, runGH: runGH)
        let headRefOid = try fetchHeadRefOid(prNumber, repository: repository, runGH: runGH)
        guard worktreeHead == headRefOid else {
            throw PRMergeError.headCommitMismatch(local: worktreeHead, pullRequest: headRefOid)
        }
        try mergePullRequest(prNumber, headRefOid: headRefOid, repository: repository, runGH: runGH)
        try verifyPullRequestMerged(prNumber, repository: repository, runGH: runGH)
        try verifyIssueClosed(number, mergedPRNumber: prNumber, repository: repository, runGH: runGH)
        try syncProjectMain(at: project.path)
    }

    private static func verifyWorktreeClean(at worktreePath: String, expectedBranch: String) throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: worktreePath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PRMergeError.worktreeNotFound(worktreePath)
        }
        let currentBranch = try GitCommand.run(["branch", "--show-current"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentBranch == expectedBranch else {
            throw PRMergeError.unexpectedWorktreeBranch(expected: expectedBranch, actual: currentBranch)
        }
        let status = try GitCommand.run(["status", "--porcelain"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status.isEmpty else {
            throw PRMergeError.dirtyWorktree(worktreePath)
        }
        return try GitCommand.run(["rev-parse", "--verify", "HEAD"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func verifyProjectMainReady(at projectPath: String) throws {
        let currentBranch = try GitCommand.run(["branch", "--show-current"], at: projectPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentBranch == "main" else {
            throw PRMergeError.unexpectedProjectBranch(expected: "main", actual: currentBranch)
        }
        let status = try GitCommand.run(["status", "--porcelain", "--untracked-files=no"], at: projectPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status.isEmpty else {
            throw PRMergeError.dirtyProjectRepository(projectPath)
        }
        if let difference = try GitCommand.mainSyncDifference(at: projectPath),
           difference == .ahead || difference == .diverged {
            throw PRMergeError.mainNotSynced(difference)
        }
    }

    private static func findOpenPullRequestNumber(
        branch: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> Int {
        let result = try runGH([
            "pr", "list",
            "--repo", repository,
            "--state", "open",
            "--head", branch,
            "--json", "number",
        ])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr list failed with status \(result.status).")
        }
        guard let items = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [[String: Any]],
              let openPR = items.first,
              let number = openPR["number"] as? Int else {
            throw PRMergeError.invalidGHOutput("gh pr list did not return an open pull request number.")
        }
        return number
    }

    private static func fetchHeadRefOid(
        _ prNumber: Int,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH(["pr", "view", String(prNumber), "--repo", repository, "--json", "headRefOid"])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr view failed with status \(result.status).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let headRefOid = json["headRefOid"] as? String, !headRefOid.isEmpty else {
            throw PRMergeError.invalidGHOutput("gh pr view did not return headRefOid.")
        }
        return headRefOid
    }

    private static func mergePullRequest(
        _ prNumber: Int,
        headRefOid: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws {
        let result = try runGH([
            "pr", "merge", String(prNumber),
            "--repo", repository,
            "--merge",
            "--match-head-commit", headRefOid,
        ])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr merge failed with status \(result.status).")
        }
    }

    private static func verifyPullRequestMerged(
        _ prNumber: Int,
        repository: String,
        runGH: GHCommand.Runner
    ) throws {
        let result = try runGH(["pr", "view", String(prNumber), "--repo", repository, "--json", "state"])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr view failed with status \(result.status).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let state = json["state"] as? String else {
            throw PRMergeError.invalidGHOutput("gh pr view did not return state.")
        }
        guard state == "MERGED" else {
            throw PRMergeError.verificationFailed("Pull request was not merged: \(state)")
        }
    }

    private static func verifyIssueClosed(
        _ issueNumber: Int,
        mergedPRNumber: Int,
        repository: String,
        runGH: GHCommand.Runner
    ) throws {
        let result = try runGH([
            "issue", "view", String(issueNumber),
            "--repo", repository,
            "--json", "state,closedByPullRequestsReferences",
        ])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh issue view failed with status \(result.status).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let state = json["state"] as? String,
              let references = json["closedByPullRequestsReferences"] as? [[String: Any]] else {
            throw PRMergeError.invalidGHOutput("gh issue view did not return close verification fields.")
        }
        let closedByMergedPR = references.contains { ($0["number"] as? Int) == mergedPRNumber }
        guard state == "CLOSED", closedByMergedPR else {
            throw PRMergeError.verificationFailed("Issue #\(issueNumber) closure by PR #\(mergedPRNumber) was not confirmed.")
        }
    }

    private static func syncProjectMain(at projectPath: String) throws {
        try GitCommand.run(["pull", "--ff-only", "origin", "main"], at: projectPath)
        let head = try GitCommand.run(["rev-parse", "--verify", "HEAD"], at: projectPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let originMain = try GitCommand.run(["rev-parse", "--verify", "refs/remotes/origin/main"], at: projectPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard head == originMain else {
            throw PRMergeError.verificationFailed("Local main HEAD does not match origin/main.")
        }
    }

    private static func ghFailed(_ result: GHCommandResult, fallback: String) -> PRMergeError {
        let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        return .ghCommandFailed(reason.isEmpty ? fallback : reason)
    }
}

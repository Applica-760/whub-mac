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

enum PRMerge {
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: @Sendable () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) async throws {
        let target = try await LocalIssueTarget.resolve(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: makeContainer
        )

        let title = try GHCommand.fetchIssueTitle(target.issueNumber, repository: target.repository, runGH: runGH)
        let worktreeHead = try verifyWorktreeClean(at: target.worktreePath, expectedBranch: target.branch)
        try verifyProjectMainReady(at: target.projectPath)
        let prNumber = try findOpenPullRequestNumber(
            issueNumber: target.issueNumber, title: title, branch: target.branch, repository: target.repository, runGH: runGH
        )
        let headRefOid = try verifyPullRequestReady(
            prNumber, issueNumber: target.issueNumber, repository: target.repository, runGH: runGH
        )
        guard worktreeHead == headRefOid else {
            throw PRMergeError.headCommitMismatch(local: worktreeHead, pullRequest: headRefOid)
        }
        try mergePullRequest(prNumber, headRefOid: headRefOid, repository: target.repository, runGH: runGH)
        try verifyPullRequestMerged(prNumber, repository: target.repository, runGH: runGH)
        try verifyIssueClosed(target.issueNumber, mergedPRNumber: prNumber, repository: target.repository, runGH: runGH)
        try syncProjectMain(at: target.projectPath)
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
        issueNumber: Int,
        title: String,
        branch: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> Int {
        let result = try runGH([
            "pr", "list",
            "--repo", repository,
            "--state", "open",
            "--head", branch,
            "--json", "number,url,title,body,baseRefName,headRefName",
        ])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr list failed with status \(result.status).")
        }
        return try validateOpenPullRequestList(
            result.standardOutput,
            issueNumber: issueNumber,
            title: title,
            branch: branch
        )
    }

    static func validateOpenPullRequestList(
        _ jsonOutput: String,
        issueNumber: Int,
        title: String,
        branch: String
    ) throws -> Int {
        guard let items = try? JSONSerialization.jsonObject(with: Data(jsonOutput.utf8)) as? [[String: Any]] else {
            throw PRMergeError.invalidGHOutput("gh pr list did not return a pull request list.")
        }
        guard let openPR = items.first else {
            throw PRMergeError.openPullRequestNotFound(branch: branch)
        }
        guard items.count == 1 else {
            throw PRMergeError.multipleOpenPullRequests(branch: branch, count: items.count)
        }
        guard let number = openPR["number"] as? Int,
              let url = openPR["url"] as? String, !url.isEmpty,
              let prTitle = openPR["title"] as? String,
              let body = openPR["body"] as? String,
              let base = openPR["baseRefName"] as? String,
              let head = openPR["headRefName"] as? String else {
            throw PRMergeError.invalidGHOutput("gh pr list returned an incomplete pull request.")
        }
        guard base == "main", head == branch, prTitle == title,
              body.trimmingCharacters(in: .whitespacesAndNewlines) == "Closes #\(issueNumber)" else {
            throw PRMergeError.unexpectedOpenPullRequest(url: url)
        }
        return number
    }

    private static func verifyPullRequestReady(
        _ prNumber: Int,
        issueNumber: Int,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH([
            "pr", "view", String(prNumber),
            "--repo", repository,
            "--json", "headRefOid,mergeable,reviewDecision,mergeStateStatus,statusCheckRollup,closingIssuesReferences",
        ])
        guard result.status == 0 else {
            throw ghFailed(result, fallback: "gh pr view failed with status \(result.status).")
        }
        return try validatePullRequestReady(
            result.standardOutput,
            issueNumber: issueNumber,
            repository: repository
        )
    }

    static func validatePullRequestReady(
        _ jsonOutput: String,
        issueNumber: Int,
        repository: String
    ) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: Data(jsonOutput.utf8)) as? [String: Any],
              let headRefOid = json["headRefOid"] as? String, !headRefOid.isEmpty,
              let mergeable = json["mergeable"] as? String,
              let review = json["reviewDecision"] as? String,
              let mergeState = json["mergeStateStatus"] as? String,
              let checks = json["statusCheckRollup"],
              let references = json["closingIssuesReferences"] as? [[String: Any]] else {
            throw PRMergeError.invalidGHOutput("gh pr view did not return merge verification fields.")
        }
        guard mergeable == "MERGEABLE" else {
            throw PRMergeError.notMergeable(mergeable)
        }
        guard review != "REVIEW_REQUIRED", review != "CHANGES_REQUESTED" else {
            throw PRMergeError.reviewNotApproved(review)
        }
        guard mergeState != "BEHIND", mergeState != "BLOCKED" else {
            throw PRMergeError.mergeStateNotReady(mergeState)
        }
        try verifyChecksPassed(checks)
        guard containsReference(references, number: issueNumber, repository: repository) else {
            throw PRMergeError.closingIssueNotLinked(issueNumber: issueNumber)
        }
        return headRefOid
    }

    private static func verifyChecksPassed(_ rollup: Any) throws {
        if rollup is NSNull { return }
        guard let checks = rollup as? [[String: Any]] else {
            throw PRMergeError.invalidGHOutput("gh pr view returned an invalid statusCheckRollup.")
        }
        for check in checks {
            switch check["__typename"] as? String {
            case "CheckRun":
                guard let name = check["name"] as? String, let status = check["status"] as? String else {
                    throw PRMergeError.invalidGHOutput("gh pr view returned an incomplete check run.")
                }
                guard status == "COMPLETED" else {
                    throw PRMergeError.checksNotPassed("\(name): \(status)")
                }
                guard let conclusion = check["conclusion"] as? String, !conclusion.isEmpty else {
                    throw PRMergeError.invalidGHOutput("gh pr view returned a completed check run without a conclusion.")
                }
                guard ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(conclusion) else {
                    throw PRMergeError.checksNotPassed("\(name): \(conclusion)")
                }
            case "StatusContext":
                guard let context = check["context"] as? String, let state = check["state"] as? String else {
                    throw PRMergeError.invalidGHOutput("gh pr view returned an incomplete status context.")
                }
                guard state == "SUCCESS" else {
                    throw PRMergeError.checksNotPassed("\(context): \(state)")
                }
            default:
                throw PRMergeError.invalidGHOutput("gh pr view returned an unknown status check type.")
            }
        }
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
            throw PRMergeError.pullRequestNotMerged(state: state)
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
        guard state == "CLOSED", containsReference(references, number: mergedPRNumber, repository: repository) else {
            throw PRMergeError.issueNotClosedByPullRequest(
                issueNumber: issueNumber, pullRequestNumber: mergedPRNumber, state: state
            )
        }
    }

    private static func containsReference(_ references: [[String: Any]], number: Int, repository: String) -> Bool {
        let ownerAndName = repository.split(separator: "/").suffix(2).joined(separator: "/")
        return references.contains { reference in
            guard reference["number"] as? Int == number,
                  let repo = reference["repository"] as? [String: Any],
                  let name = repo["name"] as? String,
                  let owner = repo["owner"] as? [String: Any],
                  let login = owner["login"] as? String else { return false }
            return "\(login)/\(name)".caseInsensitiveCompare(ownerAndName) == .orderedSame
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

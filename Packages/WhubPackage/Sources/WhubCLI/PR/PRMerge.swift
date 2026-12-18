import Foundation
import SwiftData
import WhubCore

enum PRMergeError: LocalizedError, Equatable {
    case projectNotFound(String)
    case missingGitURL(String)
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case invalidTarget(String)
    case ghCommandFailed(String)
    case invalidGHOutput(String)
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .missingGitURL(name): "Project Git URL is not configured: \(name)"
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case let .invalidTarget(reason): reason
        case let .ghCommandFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        case let .verificationFailed(reason): reason
        }
    }
}

@MainActor
enum PRMerge {
    private struct Target {
        let issueNumber: Int
        let repository: String
        let projectPath: String
        let branch: String
    }

    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws {
        let container = try makeContainer()
        let target = try resolveTarget(
            projectName: projectName,
            issueNumber: issueNumber,
            store: ProjectStore(context: container.mainContext)
        )
        let prNumber = try findOpenPullRequestNumber(target, runGH: runGH)
        let headRefOid = try fetchHeadRefOid(prNumber, repository: target.repository, runGH: runGH)
        try mergePullRequest(prNumber, headRefOid: headRefOid, repository: target.repository, runGH: runGH)
        try verifyPullRequestMerged(prNumber, repository: target.repository, runGH: runGH)
        try verifyIssueClosed(target.issueNumber, mergedPRNumber: prNumber, repository: target.repository, runGH: runGH)
        try syncProjectMain(at: target.projectPath)
    }

    private static func resolveTarget(
        projectName: String,
        issueNumber: String,
        store: ProjectStore
    ) throws -> Target {
        guard let project = try store.fetchProjects().first(where: { $0.name == projectName && $0.host is LocalHost }),
              let gitURL = project.gitURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !gitURL.isEmpty,
              let number = Int(issueNumber), number > 0 else {
            throw PRMergeError.invalidTarget("Invalid project or issue target: \(projectName) \(issueNumber)")
        }
        return Target(
            issueNumber: number,
            repository: repositoryArgument(from: gitURL),
            projectPath: project.path,
            branch: "issue/\(number)"
        )
    }

    private static func repositoryArgument(from gitURL: String) -> String {
        guard let url = URL(string: gitURL), let host = url.host() else { return gitURL }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }

    private static func findOpenPullRequestNumber(
        _ target: Target,
        runGH: GHCommand.Runner
    ) throws -> Int {
        let result = try runGH([
            "pr", "list",
            "--repo", target.repository,
            "--state", "open",
            "--head", target.branch,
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

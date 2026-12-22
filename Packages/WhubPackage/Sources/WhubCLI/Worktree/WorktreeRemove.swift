import Foundation
import SwiftData
import WhubCore

enum WorktreeRemoveError: LocalizedError, Equatable {
    case worktreeNotRegistered(path: String, branch: String)
    case issueNotClosedByMergedPR(issueNumber: Int, branch: String)
    case mainNotSynced(MainSyncDifference)
    case dirtyWorktree(String)
    case branchNotMergedIntoMain(branch: String)
    case ghCommandFailed(String)
    case invalidGHOutput(String)
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .worktreeNotRegistered(path, branch):
            "Worktree is not registered for \(branch) at \(path)."
        case let .issueNotClosedByMergedPR(issueNumber, branch):
            "Issue #\(issueNumber) was not closed by a merged pull request from \(branch) to main."
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case let .dirtyWorktree(path): "Worktree has uncommitted or untracked changes: \(path)"
        case let .branchNotMergedIntoMain(branch): "Branch \(branch) is not merged into main."
        case let .ghCommandFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        case let .verificationFailed(reason): reason
        }
    }
}

@MainActor
enum WorktreeRemove {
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

        try verifyIssueClosedByMergedPR(number, branch: branch, repository: repository, runGH: runGH)
        try verifyWorktreeRegistered(at: worktreePath, branch: branch, in: project.path)
        try verifyMainSynced(at: project.path)
        try verifyWorktreeClean(at: worktreePath)
        try verifyBranchMergedIntoMain(branch, in: project.path)

        try removeWorktree(at: worktreePath, in: project.path)
        try deleteLocalBranch(branch, in: project.path)
        try deleteRemoteBranchIfPresent(branch, in: project.path)
    }

    private static func verifyIssueClosedByMergedPR(
        _ issueNumber: Int,
        branch: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws {
        let output = try GHCommand.viewIssue(
            issueNumber,
            repository: repository,
            fields: "number,state,closedByPullRequestsReferences",
            runGH: runGH
        )
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let state = json["state"] as? String,
              let references = json["closedByPullRequestsReferences"] as? [[String: Any]] else {
            throw WorktreeRemoveError.invalidGHOutput("gh issue view did not return close verification fields.")
        }
        guard state == "CLOSED" else {
            throw WorktreeRemoveError.issueNotClosedByMergedPR(issueNumber: issueNumber, branch: branch)
        }

        let candidatePRNumbers = matchingPRNumbers(in: references, repository: repository)
        for prNumber in candidatePRNumbers {
            if try isMergedPullRequest(prNumber, branch: branch, repository: repository, runGH: runGH) {
                return
            }
        }
        throw WorktreeRemoveError.issueNotClosedByMergedPR(issueNumber: issueNumber, branch: branch)
    }

    private static func matchingPRNumbers(in references: [[String: Any]], repository: String) -> [Int] {
        let ownerAndName = repository.split(separator: "/").suffix(2).joined(separator: "/")
        return references.compactMap { reference in
            guard let number = reference["number"] as? Int,
                  let repo = reference["repository"] as? [String: Any],
                  let name = repo["name"] as? String,
                  let owner = repo["owner"] as? [String: Any],
                  let login = owner["login"] as? String,
                  "\(login)/\(name)".caseInsensitiveCompare(ownerAndName) == .orderedSame else {
                return nil
            }
            return number
        }
    }

    private static func isMergedPullRequest(
        _ prNumber: Int,
        branch: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws -> Bool {
        let result = try runGH([
            "pr", "view", String(prNumber),
            "--repo", repository,
            "--json", "state,baseRefName,headRefName",
        ])
        guard result.status == 0 else {
            let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorktreeRemoveError.ghCommandFailed(
                reason.isEmpty ? "gh pr view failed with status \(result.status)." : reason
            )
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.standardOutput.utf8)) as? [String: Any],
              let state = json["state"] as? String,
              let baseRefName = json["baseRefName"] as? String,
              let headRefName = json["headRefName"] as? String else {
            throw WorktreeRemoveError.invalidGHOutput("gh pr view did not return merge verification fields.")
        }
        return state == "MERGED" && headRefName == branch && baseRefName == "main"
    }

    private static func verifyWorktreeRegistered(at worktreePath: String, branch: String, in projectPath: String) throws {
        let entries = try parseWorktreeList(in: projectPath)
        let expectedPath = resolvePath(worktreePath)
        let expectedBranchRef = "refs/heads/\(branch)"
        let matched = entries.contains { entry in
            resolvePath(entry.path) == expectedPath && entry.branchRef == expectedBranchRef
        }
        guard matched else {
            throw WorktreeRemoveError.worktreeNotRegistered(path: worktreePath, branch: branch)
        }
    }

    private static func parseWorktreeList(in projectPath: String) throws -> [(path: String, branchRef: String?)] {
        let output = try GitCommand.run(["worktree", "list", "--porcelain"], at: projectPath)
        var entries: [(path: String, branchRef: String?)] = []
        var currentPath: String?
        var currentBranch: String?

        for line in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.isEmpty {
                if let path = currentPath {
                    entries.append((path: path, branchRef: currentBranch))
                }
                currentPath = nil
                currentBranch = nil
            } else if line.hasPrefix("worktree ") {
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("branch ") {
                currentBranch = String(line.dropFirst("branch ".count))
            }
        }
        if let path = currentPath {
            entries.append((path: path, branchRef: currentBranch))
        }
        return entries
    }

    private static func resolvePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func verifyMainSynced(at projectPath: String) throws {
        if let difference = try GitCommand.mainSyncDifference(at: projectPath) {
            throw WorktreeRemoveError.mainNotSynced(difference)
        }
    }

    private static func verifyWorktreeClean(at worktreePath: String) throws {
        let status = try GitCommand.run(["status", "--porcelain"], at: worktreePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard status.isEmpty else {
            throw WorktreeRemoveError.dirtyWorktree(worktreePath)
        }
    }

    private static func verifyBranchMergedIntoMain(_ branch: String, in projectPath: String) throws {
        guard try GitCommand.isAncestor(branch, of: "main", at: projectPath) else {
            throw WorktreeRemoveError.branchNotMergedIntoMain(branch: branch)
        }
    }

    private static func removeWorktree(at worktreePath: String, in projectPath: String) throws {
        try GitCommand.run(["worktree", "remove", worktreePath], at: projectPath)
        guard !FileManager.default.fileExists(atPath: worktreePath) else {
            throw WorktreeRemoveError.verificationFailed("Worktree directory still exists after removal: \(worktreePath)")
        }
        let expectedPath = resolvePath(worktreePath)
        let stillListed = try parseWorktreeList(in: projectPath).contains { resolvePath($0.path) == expectedPath }
        guard !stillListed else {
            throw WorktreeRemoveError.verificationFailed("Worktree registration still exists after removal: \(worktreePath)")
        }
    }

    private static func deleteLocalBranch(_ branch: String, in projectPath: String) throws {
        try GitCommand.run(["branch", "-d", branch], at: projectPath)
        guard try !GitCommand.refExists("refs/heads/\(branch)", at: projectPath) else {
            throw WorktreeRemoveError.verificationFailed("Local branch still exists after deletion: \(branch)")
        }
    }

    private static func deleteRemoteBranchIfPresent(_ branch: String, in projectPath: String) throws {
        guard try remoteBranchExists(branch, in: projectPath) else { return }
        try GitCommand.run(["push", "origin", "--delete", branch], at: projectPath)
        guard try !remoteBranchExists(branch, in: projectPath) else {
            throw WorktreeRemoveError.verificationFailed("Remote branch still exists after deletion: origin/\(branch)")
        }
    }

    private static func remoteBranchExists(_ branch: String, in projectPath: String) throws -> Bool {
        let output = try GitCommand.run(["ls-remote", "--heads", "origin", "refs/heads/\(branch)"], at: projectPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !output.isEmpty
    }
}

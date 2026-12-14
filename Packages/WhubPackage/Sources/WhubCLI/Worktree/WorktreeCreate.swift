import Foundation
import SwiftData
import WhubCore

enum WorktreeCreateError: LocalizedError, Equatable {
    case projectNotFound(String)
    case missingGitURL(String)
    case remoteHostUnsupported(String, host: String)
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case mainNotSynced(MainSyncDifference)
    case worktreePathAlreadyExists(String)
    case localBranchAlreadyExists(String)
    case remoteBranchAlreadyExists(String)
    case ghCommandFailed(String)
    case issueBranchNotLinked(issueNumber: Int, branch: String)
    case pushVerificationFailed(String)

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .missingGitURL(name): "Project Git URL is not configured: \(name)"
        case let .remoteHostUnsupported(name, host): "Remote host is not supported for project \(name) (\(host))."
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case let .worktreePathAlreadyExists(path): "Worktree path already exists: \(path)"
        case let .localBranchAlreadyExists(branch): "Local branch already exists: \(branch)"
        case let .remoteBranchAlreadyExists(branch): "Remote branch already exists: origin/\(branch)"
        case let .ghCommandFailed(reason): reason
        case let .issueBranchNotLinked(issueNumber, branch): "Branch \(branch) is not linked to issue \(issueNumber)."
        case let .pushVerificationFailed(status): "Branch tracking or push state could not be verified: \(status)"
        }
    }
}

@MainActor
enum WorktreeCreate {
    private struct Target {
        let issueNumber: Int
        let repository: String
        let projectPath: String
        let worktreePath: String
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
        try verifyIssue(target.issueNumber, repository: target.repository, runGH: runGH)
        try verifyMainSynced(at: target.projectPath)
        try verifyNotExists(branch: target.branch, worktreePath: target.worktreePath, in: target.projectPath)

        try createWorktree(branch: target.branch, at: target.worktreePath, in: target.projectPath)
        try linkIssueBranch(target.issueNumber, branch: target.branch, repository: target.repository, runGH: runGH)
        try GitCommand.run(["push", "-u", "origin", target.branch], at: target.worktreePath)
        try verifyPushedBranch(target.branch, at: target.worktreePath)
    }

    private static func resolveTarget(
        projectName: String,
        issueNumber: String,
        store: ProjectStore
    ) throws -> Target {
        let projects = try store.fetchProjects().filter { $0.name == projectName }
        guard !projects.isEmpty else { throw WorktreeCreateError.projectNotFound(projectName) }
        guard let project = projects.first(where: { $0.host is LocalHost }) else {
            throw WorktreeCreateError.remoteHostUnsupported(projectName, host: projects[0].host.name)
        }
        guard let gitURL = project.gitURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !gitURL.isEmpty else {
            throw WorktreeCreateError.missingGitURL(projectName)
        }
        guard let number = Int(issueNumber), number > 0 else {
            throw WorktreeCreateError.invalidIssueNumber(issueNumber)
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

    private static func verifyIssue(_ number: Int, repository: String, runGH: GHCommand.Runner) throws {
        let result = try runGH(["issue", "view", String(number), "--repo", repository, "--json", "number"])
        let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)

        guard result.status != 0 else { return }
        if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
            throw WorktreeCreateError.issueNotFound(number)
        }
        throw WorktreeCreateError.issueLookupFailed(message)
    }

    private static func verifyMainSynced(at projectPath: String) throws {
        if let difference = try GitCommand.mainSyncDifference(at: projectPath) {
            throw WorktreeCreateError.mainNotSynced(difference)
        }
    }

    private static func verifyNotExists(branch: String, worktreePath: String, in projectPath: String) throws {
        guard !FileManager.default.fileExists(atPath: worktreePath) else {
            throw WorktreeCreateError.worktreePathAlreadyExists(worktreePath)
        }
        guard try !GitCommand.refExists("refs/heads/\(branch)", at: projectPath) else {
            throw WorktreeCreateError.localBranchAlreadyExists(branch)
        }
        guard try !GitCommand.refExists("refs/remotes/origin/\(branch)", at: projectPath) else {
            throw WorktreeCreateError.remoteBranchAlreadyExists(branch)
        }
    }

    private static func createWorktree(branch: String, at worktreePath: String, in projectPath: String) throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: worktreePath).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try GitCommand.run(["worktree", "add", "-b", branch, worktreePath, "main"], at: projectPath)
    }

    private static func linkIssueBranch(
        _ number: Int,
        branch: String,
        repository: String,
        runGH: GHCommand.Runner
    ) throws {
        let develop = try runGH(["issue", "develop", String(number), "--repo", repository, "--base", "main", "--name", branch])
        guard develop.status == 0 else {
            let reason = develop.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorktreeCreateError.ghCommandFailed(
                reason.isEmpty ? "gh issue develop failed with status \(develop.status)." : reason
            )
        }

        let list = try runGH(["issue", "develop", String(number), "--repo", repository, "--list"])
        guard list.status == 0 else {
            let reason = list.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorktreeCreateError.ghCommandFailed(
                reason.isEmpty ? "gh issue develop --list failed with status \(list.status)." : reason
            )
        }

        let expectedURL = "https://\(repository)/tree/\(branch)".lowercased()
        let linked = list.standardOutput
            .split(whereSeparator: \.isNewline)
            .contains { line in
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard columns.count >= 2 else { return false }
                let listedBranch = columns[0].trimmingCharacters(in: .whitespaces)
                let listedURL = columns[1].trimmingCharacters(in: .whitespaces).lowercased()
                return listedBranch == branch && listedURL == expectedURL
            }
        guard linked else {
            throw WorktreeCreateError.issueBranchNotLinked(issueNumber: number, branch: branch)
        }
    }

    private static func verifyPushedBranch(_ branch: String, at worktreePath: String) throws {
        let status = try GitCommand.run(["status", "--short", "--branch"], at: worktreePath)
        let header = status.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let expectedPrefix = "## \(branch)...origin/\(branch)"
        guard header.hasPrefix(expectedPrefix), !header.contains("ahead") else {
            throw WorktreeCreateError.pushVerificationFailed(header)
        }
    }
}

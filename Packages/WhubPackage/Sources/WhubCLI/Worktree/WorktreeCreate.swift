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
    case notImplemented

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
        case .notImplemented: "Worktree creation is not implemented yet."
        }
    }
}

@MainActor
enum WorktreeCreate {
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws {
        let container = try makeContainer()
        let store = ProjectStore(context: container.mainContext)
        let projects = try store.fetchProjects().filter { $0.name == projectName }
        guard let project = projects.first else { throw WorktreeCreateError.projectNotFound(projectName) }
        guard projects.count == 1, let gitURL = project.gitURL,
              let number = Int(issueNumber), number > 0 else {
            throw WorktreeCreateError.notImplemented
        }

        let repository = repositoryArgument(from: gitURL)
        try verifyIssue(number, repository: repository, runGH: runGH)
        if let difference = try GitCommand.mainSyncDifference(at: project.path) {
            throw WorktreeCreateError.mainNotSynced(difference)
        }

        let branch = "issue/\(number)"
        let worktreePath = project.worktreePath(issueNumber: number)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: worktreePath).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try GitCommand.run(["worktree", "add", "-b", branch, worktreePath, "main"], at: project.path)
        try linkIssueBranch(number, branch: branch, repository: repository, runGH: runGH)
        try GitCommand.run(["push", "-u", "origin", branch], at: worktreePath)
        try verifyPushedBranch(branch, at: worktreePath)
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

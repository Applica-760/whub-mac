import Foundation
import SwiftData
import WhubCore

enum WorktreeCreateError: LocalizedError, Equatable {
    case projectNotFound(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case mainNotSynced(MainSyncDifference)
    case issueBranchNotLinked(issueNumber: Int, branch: String)
    case notImplemented

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case let .issueBranchNotLinked(issueNumber, branch): "Branch \(branch) is not linked to issue \(issueNumber)."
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

        try verifyIssue(number, repository: repositoryArgument(from: gitURL), runGH: runGH)
        if let difference = try GitCommand.mainSyncDifference(at: project.path) {
            throw WorktreeCreateError.mainNotSynced(difference)
        }
        throw WorktreeCreateError.notImplemented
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
}

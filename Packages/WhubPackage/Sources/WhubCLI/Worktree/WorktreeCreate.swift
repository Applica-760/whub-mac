import Foundation
import SwiftData
import WhubCore

enum MainSyncDifference: Equatable {
    case behind
    case ahead
    case diverged
}

enum WorktreeCreateError: LocalizedError, Equatable {
    case projectNotFound(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case mainNotSynced(MainSyncDifference)
    case notImplemented

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case .mainNotSynced(.behind): "Local main is behind origin/main."
        case .mainNotSynced(.ahead): "Local main is ahead of origin/main."
        case .mainNotSynced(.diverged): "Local main and origin/main have diverged."
        case .notImplemented: "Worktree creation is not implemented yet."
        }
    }
}

@MainActor
enum WorktreeCreate {
    typealias GHRunner = ([String]) throws -> (status: Int32, standardError: String)

    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHRunner = Self.runGH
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
        throw WorktreeCreateError.notImplemented
    }

    private static func repositoryArgument(from gitURL: String) -> String {
        guard let url = URL(string: gitURL), let host = url.host() else { return gitURL }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }

    private static func verifyIssue(_ number: Int, repository: String, runGH: GHRunner) throws {
        let result = try runGH(["issue", "view", String(number), "--repo", repository, "--json", "number"])
        let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)

        guard result.status != 0 else { return }
        if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
            throw WorktreeCreateError.issueNotFound(number)
        }
        throw WorktreeCreateError.issueLookupFailed(message)
    }

    private nonisolated static func runGH(_ arguments: [String]) throws -> (status: Int32, standardError: String) {
        let process = Process()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gh"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, message)
    }
}

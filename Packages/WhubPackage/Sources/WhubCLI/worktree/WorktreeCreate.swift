import Foundation
import WhubCore

enum WorktreeCreateError: LocalizedError {
    case projectNotFound(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case notImplemented

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case .notImplemented: "Worktree creation is not implemented yet."
        }
    }
}

@MainActor
enum WorktreeCreate {
    static func run(projectName: String, issueNumber: String) throws {
        let container = try Container.make()
        let store = ProjectStore(context: container.mainContext)
        let projects = try store.fetchProjects().filter { $0.name == projectName }
        guard let project = projects.first else { throw WorktreeCreateError.projectNotFound(projectName) }
        guard projects.count == 1, let gitURL = project.gitURL,
              let number = Int(issueNumber), number > 0 else {
            throw WorktreeCreateError.notImplemented
        }

        try verifyIssue(number, repository: repositoryArgument(from: gitURL))
        throw WorktreeCreateError.notImplemented
    }

    private static func repositoryArgument(from gitURL: String) -> String {
        guard let url = URL(string: gitURL), let host = url.host() else { return gitURL }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }

    private static func verifyIssue(_ number: Int, repository: String) throws {
        let process = Process()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gh", "issue", "view", String(number), "--repo", repository, "--json", "number"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()

        guard process.terminationStatus != 0 else { return }
        if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
            throw WorktreeCreateError.issueNotFound(number)
        }
        throw WorktreeCreateError.issueLookupFailed(message)
    }
}

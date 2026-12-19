import Foundation
import WhubCore

enum IssueTargetError: LocalizedError, Equatable {
    case projectNotFound(String)
    case missingGitURL(String)
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case invalidGHOutput(String)

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .missingGitURL(name): "Project Git URL is not configured: \(name)"
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        }
    }
}

@MainActor
struct IssueTarget: Equatable {
    let issueNumber: Int
    let repository: String
    let projectPath: String
    let worktreePath: String
    let branch: String

    static func resolve(
        projectName: String,
        issueNumber: String,
        store: ProjectStore
    ) throws -> IssueTarget {
        guard let project = try store.fetchProjects().first(where: { $0.name == projectName && $0.host is LocalHost }) else {
            throw IssueTargetError.projectNotFound(projectName)
        }
        guard let gitURL = project.gitURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !gitURL.isEmpty else {
            throw IssueTargetError.missingGitURL(projectName)
        }
        guard let number = Int(issueNumber), number > 0 else {
            throw IssueTargetError.invalidIssueNumber(issueNumber)
        }
        return IssueTarget(
            issueNumber: number,
            repository: repositoryArgument(from: gitURL),
            projectPath: project.path,
            worktreePath: project.worktreePath(issueNumber: number),
            branch: "issue/\(number)"
        )
    }

    static func verifyIssue(
        _ number: Int,
        repository: String,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws {
        _ = try runIssueView(number, repository: repository, fields: "number", runGH: runGH)
    }

    static func fetchIssueTitle(
        _ number: Int,
        repository: String,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws -> String {
        let output = try runIssueView(number, repository: repository, fields: "number,title", runGH: runGH)
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty else {
            throw IssueTargetError.invalidGHOutput("gh issue view did not return a title.")
        }
        return title
    }

    private static func runIssueView(
        _ number: Int,
        repository: String,
        fields: String,
        runGH: GHCommand.Runner
    ) throws -> String {
        let result = try runGH(["issue", "view", String(number), "--repo", repository, "--json", fields])
        guard result.status == 0 else {
            let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
                throw IssueTargetError.issueNotFound(number)
            }
            throw IssueTargetError.issueLookupFailed(message)
        }
        return result.standardOutput
    }

    private static func repositoryArgument(from gitURL: String) -> String {
        guard let url = URL(string: gitURL), let host = url.host() else { return gitURL }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }
}

import Foundation
import WhubCore

enum IssueTargetError: LocalizedError, Equatable {
    case projectNotFound(String)
    case missingGitURL(String)
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case invalidGHOutput(String)
    case notImplemented

    var errorDescription: String? {
        switch self {
        case let .projectNotFound(name): "Project was not found: \(name)"
        case let .missingGitURL(name): "Project Git URL is not configured: \(name)"
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case let .invalidGHOutput(reason): reason
        case .notImplemented: "IssueTarget is not implemented yet."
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
        _ = (projectName, issueNumber, store)
        throw IssueTargetError.notImplemented
    }

    static func fetchIssueTitle(
        _ number: Int,
        repository: String,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws -> String {
        _ = (number, repository, runGH)
        throw IssueTargetError.notImplemented
    }
}

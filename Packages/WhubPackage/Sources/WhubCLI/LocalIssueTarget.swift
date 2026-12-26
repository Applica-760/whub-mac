import SwiftData
import WhubCore

struct LocalIssueTarget: Sendable {
    let projectPath: String
    let repository: String
    let issueNumber: Int
    let branch: String
    let worktreePath: String

    @MainActor
    static func resolve(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer
    ) throws -> LocalIssueTarget {
        let container = try makeContainer()
        let project = try ProjectStore(context: container.mainContext).localProject(named: projectName)
        let repository = try project.requireGitRepository()
        let number = try GHCommand.parseIssueNumber(issueNumber)
        return LocalIssueTarget(
            projectPath: project.path,
            repository: repository,
            issueNumber: number,
            branch: project.issueBranch(issueNumber: number),
            worktreePath: project.worktreePath(issueNumber: number)
        )
    }
}

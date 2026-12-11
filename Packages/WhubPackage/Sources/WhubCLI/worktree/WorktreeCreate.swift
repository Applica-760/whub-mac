import Foundation

enum WorktreeCreate {
    static func run(projectName: String, issueNumber: String) throws {
        throw NotImplemented()
    }

    private struct NotImplemented: LocalizedError {
        var errorDescription: String? { "Worktree creation is not implemented yet." }
    }
}

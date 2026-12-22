import Foundation
import Testing
@testable import WhubCLI

enum WorktreeRemoveTestSupport {
    static let projectName = "fixture-project"
    static let owner = "fixture-owner"
    static let repositoryName = "fixture-repository"
    static let repository = "\(owner)/\(repositoryName)"
    static let issueNumber = 191
    static let issueNumberText = "191"
    static let prNumber = 220

    @MainActor
    static func makeMergedFixture() throws -> (
        fixture: ProjectRepositoryFixture,
        worktree: (url: URL, branch: String),
        commit: String
    ) {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        let worktree = try fixture.addWorktree(issueNumber: issueNumber, pushInitialBranch: true)
        try fixture.addCommit("feature.txt", content: "done", message: "feat:done", in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let commit = try fixture.revParse("HEAD", at: worktree.url)
        try fixture.mergeOriginBranchIntoMain(worktree.branch, message: "Merge pull request #\(prNumber)")
        try GitCommand.run(["pull", "-q", "--ff-only", "origin", "main"], at: fixture.projectURL.path)
        return (fixture, worktree, commit)
    }

    static func closedIssueJSON(
        state: String = "CLOSED",
        references: [(number: Int, owner: String, name: String)] = [(prNumber, owner, repositoryName)]
    ) -> String {
        let refs = references.map { ref in
            #"{"number":\#(ref.number),"repository":{"name":"\#(ref.name)","owner":{"login":"\#(ref.owner)"}}}"#
        }.joined(separator: ",")
        return #"{"number":\#(issueNumber),"state":"\#(state)","closedByPullRequestsReferences":[\#(refs)]}"#
    }

    static func prViewJSON(
        state: String = "MERGED",
        base: String = "main",
        head: String = "issue/191"
    ) -> String {
        #"{"state":"\#(state)","baseRefName":"\#(base)","headRefName":"\#(head)"}"#
    }

    static func stubGH(
        issueJSON: String = closedIssueJSON(),
        prResults: [Int: GHCommandResult] = [prNumber: GHCommandResult(status: 0, standardOutput: prViewJSON())],
        onPRView: (([String]) -> Void)? = nil
    ) -> GHCommand.Runner {
        { arguments in
            if arguments.starts(with: ["issue", "view"]) {
                return GHCommandResult(status: 0, standardOutput: issueJSON)
            }
            if arguments.starts(with: ["pr", "view"]) {
                onPRView?(arguments)
                if arguments.count >= 3, let number = Int(arguments[2]), let result = prResults[number] {
                    return result
                }
                return GHCommandResult(status: 1, standardError: "Unexpected pr view call: \(arguments)")
            }
            return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
        }
    }

    @MainActor
    static func expectPreserved(
        fixture: ProjectRepositoryFixture,
        worktree: (url: URL, branch: String)
    ) throws {
        #expect(FileManager.default.fileExists(atPath: worktree.url.path))
        #expect(try GitCommand.refExists("refs/heads/\(worktree.branch)", at: fixture.projectURL.path))
        #expect(fixture.remoteBranchExists(worktree.branch))
    }
}

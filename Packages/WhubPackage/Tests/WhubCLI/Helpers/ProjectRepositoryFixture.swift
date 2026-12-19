import Foundation
import SwiftData
@testable import WhubCLI
import WhubCore

@MainActor
func makeTestWorkspaceContainer() throws -> ModelContainer {
    let container = try ModelContainer(
        for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    container.mainContext.autosaveEnabled = false
    return container
}

@MainActor
func makeTestProjectContainer(
    projectName: String,
    gitURL: String?,
    basePath: String = "/fixture-workspace"
) throws -> ModelContainer {
    let container = try makeTestWorkspaceContainer()
    let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: basePath)
    _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: gitURL, host: host)
    return container
}

@MainActor
struct ProjectRepositoryFixture {
    let container: ModelContainer
    let base: URL
    let project: Project
    let originURL: URL
    let seedURL: URL
    let projectURL: URL

    static func make(projectName: String, repository: String) throws -> ProjectRepositoryFixture {
        let container = try makeTestWorkspaceContainer()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: base.path)
        let project = try ProjectStore(context: container.mainContext).add(
            name: projectName,
            gitURL: "https://github.com/\(repository).git",
            host: host
        )
        let projectURL = URL(fileURLWithPath: project.path)
        let originURL = base.appendingPathComponent("origin.git")
        let seedURL = base.appendingPathComponent("seed")
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: seedURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try GitCommand.run(["init", "--bare", "-q", "-b", "main"], at: originURL.path)
        try GitCommand.run(["init", "-q", "-b", "main"], at: seedURL.path)
        try configureRepository(at: seedURL)
        try GitCommand.run(["remote", "add", "origin", originURL.path], at: seedURL.path)
        try addCommit("README.md", content: "initial", message: "initial", in: seedURL)
        try GitCommand.run(["push", "-q", "-u", "origin", "main"], at: seedURL.path)

        try GitCommand.run(["clone", "-q", originURL.path, projectURL.path], at: base.path)
        try configureRepository(at: projectURL)

        return ProjectRepositoryFixture(
            container: container,
            base: base,
            project: project,
            originURL: originURL,
            seedURL: seedURL,
            projectURL: projectURL
        )
    }

    func worktreeURL(issueNumber: Int) -> URL {
        URL(fileURLWithPath: project.worktreePath(issueNumber: issueNumber))
    }

    @discardableResult
    func addWorktree(issueNumber: Int, pushInitialBranch: Bool = false) throws -> (url: URL, branch: String) {
        let url = worktreeURL(issueNumber: issueNumber)
        let branch = "issue/\(issueNumber)"
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try GitCommand.run(["worktree", "add", "-b", branch, url.path, "main"], at: projectURL.path)
        if pushInitialBranch {
            try GitCommand.run(["push", "-q", "-u", "origin", branch], at: url.path)
        }
        return (url, branch)
    }

    func addCommit(_ file: String, content: String, message: String, in directory: URL) throws {
        try Self.addCommit(file, content: content, message: message, in: directory)
    }

    func revParse(_ ref: String, at directory: URL) throws -> String {
        try GitCommand.run(["rev-parse", "--verify", ref], at: directory.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func remoteBranchExists(_ branchName: String) -> Bool {
        (try? GitCommand.refExists("refs/heads/\(branchName)", at: originURL.path)) ?? false
    }

    func mergeOriginBranchIntoMain(_ branchName: String, message: String) throws {
        try GitCommand.run(["fetch", "-q", "origin"], at: seedURL.path)
        try GitCommand.run(["checkout", "-q", "main"], at: seedURL.path)
        try GitCommand.run(["pull", "-q", "--ff-only", "origin", "main"], at: seedURL.path)
        try GitCommand.run(["merge", "-q", "--no-ff", "-m", message, "origin/\(branchName)"], at: seedURL.path)
        try GitCommand.run(["push", "-q", "origin", "main"], at: seedURL.path)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: base)
    }

    private static func configureRepository(at directory: URL) throws {
        try GitCommand.run(["config", "user.name", "Test"], at: directory.path)
        try GitCommand.run(["config", "user.email", "test@example.invalid"], at: directory.path)
        try GitCommand.run(["config", "commit.gpgsign", "false"], at: directory.path)
        try GitCommand.run(["config", "core.hooksPath", "/dev/null"], at: directory.path)
    }

    private static func addCommit(_ file: String, content: String, message: String, in directory: URL) throws {
        try Data(content.utf8).write(to: directory.appendingPathComponent(file))
        try GitCommand.run(["add", file], at: directory.path)
        try GitCommand.run(["commit", "-q", "-m", message], at: directory.path)
    }
}

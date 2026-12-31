import Foundation
import SwiftData
import Testing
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

enum DirtyWorktreeState {
    case modified
    case staged
    case untracked
}

private struct RepositoryTemplate: Sendable {
    let originURL: URL
    let projectURL: URL

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cached: Result<RepositoryTemplate, Error>?

    static func shared() throws -> RepositoryTemplate {
        lock.lock()
        defer { lock.unlock() }
        if let cached {
            return try cached.get()
        }
        let result = Result { try create() }
        cached = result
        return try result.get()
    }

    private static func create() throws -> RepositoryTemplate {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("whub-cli-fixture-template-\(UUID().uuidString)")
        let originURL = root.appendingPathComponent("origin.git")
        let projectURL = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)

        try GitCommand.run(["init", "--bare", "-q", "-b", "main"], at: originURL.path)
        try GitCommand.run(["init", "-q", "-b", "main"], at: projectURL.path)
        try configureRepository(at: projectURL)
        try GitCommand.run(["remote", "add", "origin", originURL.path], at: projectURL.path)
        try Data("initial".utf8).write(to: projectURL.appendingPathComponent("README.md"))
        try GitCommand.run(["add", "README.md"], at: projectURL.path)
        try GitCommand.run(["commit", "-q", "-m", "initial"], at: projectURL.path)
        try GitCommand.run(["push", "-q", "-u", "origin", "main"], at: projectURL.path)
        return RepositoryTemplate(originURL: originURL, projectURL: projectURL)
    }

    private static func configureRepository(at directory: URL) throws {
        try GitCommand.run(["config", "user.name", "Test"], at: directory.path)
        try GitCommand.run(["config", "user.email", "test@example.invalid"], at: directory.path)
        try GitCommand.run(["config", "commit.gpgsign", "false"], at: directory.path)
        try GitCommand.run(["config", "core.hooksPath", "/dev/null"], at: directory.path)
    }
}

struct ProjectRepositoryFixture: Sendable {
    let container: ModelContainer
    let base: URL
    let projectName: String
    let originURL: URL
    let projectURL: URL
    private let worktreesDirectory: URL
    private let seedURLStorage: URL

    static func make(projectName: String, repository: String) async throws -> ProjectRepositoryFixture {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        do {
            let registration = try await registerProject(projectName: projectName, repository: repository, basePath: base.path)
            let projectURL = URL(fileURLWithPath: registration.projectPath)
            let originURL = base.appendingPathComponent("origin.git")
            let seedURL = base.appendingPathComponent("seed")

            try copyInitialRepositories(originURL: originURL, projectURL: projectURL)

            return ProjectRepositoryFixture(
                container: registration.container,
                base: base,
                projectName: projectName,
                originURL: originURL,
                projectURL: projectURL,
                worktreesDirectory: URL(fileURLWithPath: registration.worktreesPath),
                seedURLStorage: seedURL
            )
        } catch {
            Self.cleanup(base)
            throw error
        }
    }

    static func copyInitialRepositories(originURL: URL, projectURL: URL) throws {
        let template = try RepositoryTemplate.shared()
        try FileManager.default.createDirectory(at: originURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: template.originURL, to: originURL)
        try copyProject(from: template, to: projectURL, originURL: originURL)
    }

    static func ensureSeedRepository(at seedURL: URL, originURL: URL) throws -> URL {
        if !FileManager.default.fileExists(atPath: seedURL.path) {
            let template = try RepositoryTemplate.shared()
            try FileManager.default.createDirectory(at: seedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copyProject(from: template, to: seedURL, originURL: originURL)
        }
        return seedURL
    }

    func ensureSeedURL() throws -> URL {
        try Self.ensureSeedRepository(at: seedURLStorage, originURL: originURL)
    }

    func worktreeURL(issueNumber: Int) -> URL {
        worktreesDirectory.appendingPathComponent("\(projectName)-\(issueNumber)")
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

    func addPushedWorktree(
        issueNumber: Int,
        file: String = "feature.txt",
        content: String = "feature",
        message: String = "feat:feature"
    ) throws -> (url: URL, branch: String, head: String) {
        let worktree = try addWorktree(issueNumber: issueNumber, pushInitialBranch: true)
        try addCommit(file, content: content, message: message, in: worktree.url)
        try GitCommand.run(["push", "-q", "origin", worktree.branch], at: worktree.url.path)
        let head = try revParse("HEAD", at: worktree.url)
        return (worktree.url, worktree.branch, head)
    }

    func makeDirty(_ state: DirtyWorktreeState, at directory: URL) throws {
        switch state {
        case .modified:
            try Data("modified".utf8).write(to: directory.appendingPathComponent("README.md"))
        case .staged:
            try Data("staged".utf8).write(to: directory.appendingPathComponent("staged.txt"))
            try GitCommand.run(["add", "staged.txt"], at: directory.path)
        case .untracked:
            try Data("untracked".utf8).write(to: directory.appendingPathComponent("untracked.txt"))
        }
    }

    func divergeMain(_ difference: MainSyncDifference) throws {
        if difference == .behind || difference == .diverged {
            let seedURL = try ensureSeedURL()
            try addCommit("remote.txt", content: "remote", message: "chore:remote", in: seedURL)
            try GitCommand.run(["push", "-q", "origin", "main"], at: seedURL.path)
        }
        if difference == .ahead || difference == .diverged {
            try addCommit("local.txt", content: "local", message: "chore:local", in: projectURL)
        }
    }

    func addCommit(_ file: String, content: String, message: String, in directory: URL) throws {
        try Self.addCommit(file, content: content, message: message, in: directory)
    }

    func revParse(_ ref: String, at directory: URL) throws -> String {
        let options = directory == originURL ? ["--git-dir=."] : []
        return try GitCommand.run(options + ["rev-parse", "--verify", ref], at: directory.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func remoteBranchExists(_ branchName: String) -> Bool {
        do {
            return try Self.remoteBranchExists(branchName, at: originURL)
        } catch {
            Issue.record(error)
            return false
        }
    }

    static func remoteBranchExists(_ branchName: String, at originURL: URL) throws -> Bool {
        let ref = "refs/heads/\(branchName)"
        let refs = try GitCommand.run(["--git-dir=.", "for-each-ref", "--format=%(refname)", ref], at: originURL.path)
        return refs.split(separator: "\n").contains { $0 == ref }
    }

    func mergeOriginBranchIntoMain(_ branchName: String, message: String) throws {
        let seedURL = try ensureSeedURL()
        try GitCommand.run(["fetch", "-q", "origin"], at: seedURL.path)
        try GitCommand.run(["checkout", "-q", "main"], at: seedURL.path)
        try GitCommand.run(["pull", "-q", "--ff-only", "origin", "main"], at: seedURL.path)
        try GitCommand.run(["merge", "-q", "--no-ff", "-m", message, "origin/\(branchName)"], at: seedURL.path)
        try GitCommand.run(["push", "-q", "origin", "main"], at: seedURL.path)
    }

    func cleanup() {
        Self.cleanup(base)
    }

    private static func cleanup(_ base: URL) {
        do {
            try FileManager.default.removeItem(at: base)
        } catch {
            Issue.record(error)
        }
    }

    @MainActor
    private static func registerProject(
        projectName: String,
        repository: String,
        basePath: String
    ) throws -> (container: ModelContainer, projectPath: String, worktreesPath: String) {
        let container = try makeTestWorkspaceContainer()
        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: basePath)
        let project = try ProjectStore(context: container.mainContext).add(
            name: projectName,
            gitURL: "https://github.com/\(repository).git",
            host: host
        )
        return (container, project.path, host.worktreesPath)
    }

    private static func copyProject(from template: RepositoryTemplate, to destination: URL, originURL: URL) throws {
        try FileManager.default.copyItem(at: template.projectURL, to: destination)
        let configURL = destination.appendingPathComponent(".git/config")
        let config = try String(contentsOf: configURL, encoding: .utf8)
        let updated = config.replacingOccurrences(of: template.originURL.path, with: originURL.path)
        try updated.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private static func addCommit(_ file: String, content: String, message: String, in directory: URL) throws {
        try Data(content.utf8).write(to: directory.appendingPathComponent(file))
        try GitCommand.run(["add", file], at: directory.path)
        try GitCommand.run(["commit", "-q", "-m", message], at: directory.path)
    }
}

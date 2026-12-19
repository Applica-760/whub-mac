import Foundation
import SwiftData
import Testing
@testable import WhubCore

@Suite @MainActor
struct ProjectTests {
    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.autosaveEnabled = false
        return container
    }

    @Test func localProjectReturnsRegisteredLocalProjectAndRejectsMissing() throws {
        let container = try makeContainer()
        let hosts = HostStore(context: container.mainContext)
        let localHost = try hosts.addLocal(name: "local", basePath: "/workspace")
        let remoteHost = try hosts.addRemote(
            name: "remote", basePath: "/remote", hostname: "example.internal", user: "dev", identityFile: ""
        )
        let projects = ProjectStore(context: container.mainContext)
        let localProject = try projects.add(name: "whub-mac", gitURL: "https://github.com/owner/whub-mac.git", host: localHost)
        _ = try projects.add(name: "remote-only", gitURL: "https://github.com/owner/remote-only.git", host: remoteHost)

        #expect(try projects.localProject(named: "whub-mac").persistentModelID == localProject.persistentModelID)

        let remoteError = #expect(throws: ProjectStoreError.self) {
            _ = try projects.localProject(named: "remote-only")
        }
        #expect(remoteError == .projectNotFound("remote-only"))

        let missingError = #expect(throws: ProjectStoreError.self) {
            _ = try projects.localProject(named: "unknown")
        }
        #expect(missingError == .projectNotFound("unknown"))
        #expect(missingError?.errorDescription?.contains("unknown") == true)
    }

    @Test(arguments: [
        ("https://github.com/owner/repo.git", "github.com/owner/repo"),
        ("https://github.com/owner/repo", "github.com/owner/repo"),
        ("  https://github.com/owner/repo.git  ", "github.com/owner/repo"),
    ])
    func requireGitRepositoryExtractsHostAndPath(_ gitURL: String, expected: String) throws {
        let host = LocalHost(name: "local", basePath: "/workspace")
        let project = Project(name: "repo", gitURL: gitURL, host: host)

        #expect(try project.requireGitRepository() == expected)
    }

    @Test(arguments: [nil as String?, "", "   "])
    func requireGitRepositoryThrowsWhenUnconfigured(_ gitURL: String?) {
        let host = LocalHost(name: "local", basePath: "/workspace")
        let project = Project(name: "repo", gitURL: gitURL, host: host)

        #expect(project.gitRepository == nil)
        let error = #expect(throws: ProjectStoreError.self) {
            _ = try project.requireGitRepository()
        }
        #expect(error == .missingGitURL("repo"))
        #expect(error?.errorDescription?.contains("repo") == true)
    }

    @Test func issueBranchAndWorktreePathFollowConvention() {
        let host = LocalHost(name: "local", basePath: "/workspace")
        let project = Project(name: "whub-mac", gitURL: nil, host: host)

        #expect(project.issueBranch(issueNumber: 182) == "issue/182")
        #expect(project.worktreePath(issueNumber: 182) == "/workspace/worktrees/whub-mac-182")
    }
}

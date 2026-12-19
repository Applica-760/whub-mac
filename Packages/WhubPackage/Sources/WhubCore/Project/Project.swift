import Foundation
import SwiftData

@Model
public final class Project {
    #Unique<Project>([\.host, \.name])

    public internal(set) var name: String
    public internal(set) var gitURL: String?
    public internal(set) var host: Host
    public internal(set) var isVisibleInExplorer: Bool = true

    init(name: String, gitURL: String?, host: Host) {
        self.name = name
        self.gitURL = gitURL
        self.host = host
    }

    public var path: String {
        (host.projectsPath as NSString).appendingPathComponent(name)
    }

    public var gitRepository: String? {
        guard let trimmed = gitURL?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard let url = URL(string: trimmed), let host = url.host() else { return trimmed }
        let repositoryURL = url.pathExtension == "git" ? url.deletingPathExtension() : url
        return host + repositoryURL.path()
    }

    public func requireGitRepository() throws -> String {
        guard let repository = gitRepository else {
            throw ProjectStoreError.missingGitURL(name)
        }
        return repository
    }

    public func issueBranch(issueNumber: Int) -> String {
        "issue/\(issueNumber)"
    }

    public func worktreePath(issueNumber: Int) -> String {
        (host.worktreesPath as NSString).appendingPathComponent("\(name)-\(issueNumber)")
    }

    public func worktreeIssueNumber(for path: String) -> Int? {
        let directoryName = (path as NSString).lastPathComponent
        let prefix = name + "-"
        guard directoryName.hasPrefix(prefix),
              let number = Int(directoryName.dropFirst(prefix.count)), number > 0,
              path == worktreePath(issueNumber: number) else { return nil }
        return number
    }
}

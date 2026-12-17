import Foundation
import SwiftData
import WhubCore

@MainActor
enum DownloadOperation {
    static func downloadDirectory(
        localBasePath: String,
        remoteRoot: FileLocation,
        projects: [Project],
        date: Date = Date()
    ) -> URL? {
        guard case let .remote(hostID, path) = remoteRoot else { return nil }
        let scopeName = projects.first { project in
            project.host.persistentModelID == hostID
                && (project.path == path || project.worktreeIssueNumber(for: path) != nil)
        }?.name ?? "BasePath"
        return URL(fileURLWithPath: localBasePath)
            .appendingPathComponent("downloads")
            .appendingPathComponent(scopeName)
            .appendingPathComponent(timestamp(from: date))
    }

    static func normalizedTargets(_ locations: [FileLocation]) -> [FileLocation] {
        let unique = Set(locations)
        var seen: Set<FileLocation> = []
        return locations.filter { location in
            guard seen.insert(location).inserted else { return false }
            return !unique.contains { isAncestor($0, of: location) }
        }
    }

    static func uniqueDestinationURL(in directory: URL, name: String) -> URL {
        let initial = directory.appendingPathComponent(name)
        guard itemExists(at: initial) else { return initial }
        let nsName = name as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        var index = 1
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !itemExists(at: candidate) { return candidate }
            index += 1
        }
    }

    private static func timestamp(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func itemExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func isAncestor(_ ancestor: FileLocation, of descendant: FileLocation) -> Bool {
        switch (ancestor, descendant) {
        case let (.remote(aHost, aPath), .remote(dHost, dPath)) where aHost == dHost:
            let prefix = aPath == "/" ? "/" : aPath + "/"
            return dPath != aPath && dPath.hasPrefix(prefix)
        case let (.local(aURL), .local(dURL)):
            let aPath = aURL.standardizedFileURL.path
            let dPath = dURL.standardizedFileURL.path
            let prefix = aPath == "/" ? "/" : aPath + "/"
            return dPath != aPath && dPath.hasPrefix(prefix)
        default:
            return false
        }
    }
}

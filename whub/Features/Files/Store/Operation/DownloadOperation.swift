import Foundation
import SwiftData
import WhubClient
import WhubCore

@MainActor
enum DownloadOperation {
    nonisolated struct TransferResult: Equatable, Sendable {
        let savedFiles: [URL]
        let failures: [DownloadRecord.Failure]
    }

    nonisolated struct PlannedFile: Equatable, Sendable {
        let remotePath: String
        let localParent: URL
        let fileName: String
    }

    nonisolated struct Plan: Equatable, Sendable {
        let directories: [URL]
        let files: [PlannedFile]
        let failures: [DownloadRecord.Failure]
    }

    private struct DiscoveryPlan {
        var files: [PlannedFile] = []
        var directories: [URL] = []
        var failures: [DownloadRecord.Failure] = []
        var parentCache: [String: [FilesAPI.FileEntry]] = [:]
    }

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

    static func execute(
        targets: [FileLocation],
        remoteRoot: FileLocation,
        destinationDirectory: URL,
        listDirectory: @escaping (String) async throws -> [FilesAPI.FileEntry],
        downloadFile: @escaping (String, URL) async throws -> Void
    ) async throws -> TransferResult {
        let plan = try await preparePlan(
            targets: targets,
            remoteRoot: remoteRoot,
            destinationDirectory: destinationDirectory,
            listDirectory: listDirectory
        )
        for directory in plan.directories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var savedFiles: [URL] = []
        var failures = plan.failures
        for file in plan.files {
            do {
                savedFiles.append(try await saveFile(file, downloadFile: downloadFile))
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                failures.append(.init(id: UUID(), path: file.remotePath, reason: error.localizedDescription))
            }
        }
        return TransferResult(savedFiles: savedFiles, failures: failures)
    }

    static func preparePlan(
        targets: [FileLocation],
        remoteRoot: FileLocation,
        destinationDirectory: URL,
        listDirectory: @escaping (String) async throws -> [FilesAPI.FileEntry]
    ) async throws -> Plan {
        guard case let .remote(rootHostID, rootPath) = remoteRoot else {
            throw WhubClientError.invalidPath
        }
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        var plan = DiscoveryPlan()
        for target in normalizedTargets(targets) {
            try Task.checkCancellation()
            guard let relPath = relativePath(of: target, hostID: rootHostID, rootPath: rootPath),
                  !relPath.isEmpty else {
                plan.failures.append(.init(id: UUID(), path: target.path, reason: WhubClientError.invalidPath.localizedDescription))
                continue
            }
            try await collectTarget(
                relPath,
                destinationDirectory: destinationDirectory,
                listDirectory: listDirectory,
                plan: &plan
            )
        }
        return Plan(directories: plan.directories, files: plan.files, failures: plan.failures)
    }

    static func saveFile(
        _ file: PlannedFile,
        downloadFile: @escaping (String, URL) async throws -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.localParent, withIntermediateDirectories: true)
        let tempURL = file.localParent.appendingPathComponent(".whub-download-\(UUID().uuidString).part")
        do {
            try await downloadFile(file.remotePath, tempURL)
            try Task.checkCancellation()
            let finalURL = uniqueDestinationURL(in: file.localParent, name: file.fileName)
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
            return finalURL
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private static func collectTarget(
        _ relPath: String,
        destinationDirectory: URL,
        listDirectory: @escaping (String) async throws -> [FilesAPI.FileEntry],
        plan: inout DiscoveryPlan
    ) async throws {
        let (parentRel, name) = splitRelativePath(relPath)
        guard let parentEntries = try await cachedEntries(for: parentRel, failedPath: relPath, listDirectory: listDirectory, plan: &plan) else {
            return
        }
        guard let entry = parentEntries.first(where: { $0.name == name }) else {
            plan.failures.append(.init(id: UUID(), path: relPath, reason: "対象が見つかりません。"))
            return
        }
        switch entry.kind {
        case .file:
            plan.files.append(.init(remotePath: relPath, localParent: destinationDirectory, fileName: name))
        case .directory:
            let localDir = uniqueDestinationURL(in: destinationDirectory, name: name)
            plan.directories.append(localDir)
            try await collectDirectory(remotePath: relPath, localDirectory: localDir, listDirectory: listDirectory, plan: &plan)
        case .symlink, .other:
            return
        }
    }

    private static func cachedEntries(
        for directory: String,
        failedPath: String,
        listDirectory: @escaping (String) async throws -> [FilesAPI.FileEntry],
        plan: inout DiscoveryPlan
    ) async throws -> [FilesAPI.FileEntry]? {
        if let cached = plan.parentCache[directory] { return cached }
        do {
            let fetched = try await listDirectory(directory)
            plan.parentCache[directory] = fetched
            return fetched
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            plan.failures.append(.init(id: UUID(), path: failedPath, reason: error.localizedDescription))
            return nil
        }
    }

    private static func collectDirectory(
        remotePath: String,
        localDirectory: URL,
        listDirectory: @escaping (String) async throws -> [FilesAPI.FileEntry],
        plan: inout DiscoveryPlan
    ) async throws {
        try Task.checkCancellation()
        let entries: [FilesAPI.FileEntry]
        do {
            entries = try await listDirectory(remotePath)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            plan.failures.append(.init(id: UUID(), path: remotePath, reason: error.localizedDescription))
            return
        }
        for entry in entries {
            try Task.checkCancellation()
            let childRemote = remotePath.isEmpty ? entry.name : "\(remotePath)/\(entry.name)"
            switch entry.kind {
            case .file:
                plan.files.append(.init(remotePath: childRemote, localParent: localDirectory, fileName: entry.name))
            case .directory:
                let childLocal = localDirectory.appendingPathComponent(entry.name)
                plan.directories.append(childLocal)
                try await collectDirectory(remotePath: childRemote, localDirectory: childLocal, listDirectory: listDirectory, plan: &plan)
            case .symlink, .other:
                continue
            }
        }
    }

    private static func relativePath(of location: FileLocation, hostID: PersistentIdentifier, rootPath: String) -> String? {
        guard case let .remote(targetHostID, path) = location, targetHostID == hostID else { return nil }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        if path == rootPath { return "" }
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    private static func splitRelativePath(_ relativePath: String) -> (parent: String, name: String) {
        let nsPath = relativePath as NSString
        let parent = nsPath.deletingLastPathComponent
        return (parent == "." ? "" : parent, nsPath.lastPathComponent)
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

import Combine
import Foundation
import WhubClient

@MainActor
final class DownloadStore: ObservableObject {
    struct Request {
        let projectName: String
        let targets: [FileLocation]
        let remoteRoot: FileLocation
        let destinationDirectory: URL
        var startedAt: Date = Date()
        let listDirectory: (String) async throws -> [FilesAPI.FileEntry]
        let downloadFile: (String, URL) async throws -> Void
    }

    @Published private(set) var records: [DownloadRecord] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    var hasActiveDownloads: Bool {
        records.contains { $0.isActive }
    }

    @discardableResult
    func start(_ request: Request) -> UUID {
        let id = UUID()
        let destinationURL = reserveDestinationDirectory(request.destinationDirectory)
        let initial = DownloadRecord(
            id: id,
            projectName: request.projectName,
            startedAt: request.startedAt,
            destinationURL: destinationURL,
            status: .discovering,
            completedCount: 0,
            totalCount: nil,
            failures: []
        )
        records.insert(initial, at: 0)
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            await self.run(id: id, request: request, destinationURL: destinationURL)
        }
        return id
    }

    func cancel(id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        finish(id: id, status: .cancelled)
    }

    func cancelAll() {
        for id in Array(tasks.keys) {
            cancel(id: id)
        }
    }

    private func run(id: UUID, request: Request, destinationURL: URL) async {
        defer { tasks.removeValue(forKey: id) }
        do {
            let plan = try await DownloadOperation.preparePlan(
                targets: request.targets,
                remoteRoot: request.remoteRoot,
                destinationDirectory: destinationURL,
                listDirectory: request.listDirectory
            )
            for directory in plan.directories {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            updateRecord(id: id) { record in
                record.status = .downloading
                record.totalCount = plan.files.count
                record.failures = plan.failures
            }
            try await transferFiles(plan.files, id: id, downloadFile: request.downloadFile)
            finish(id: id, status: .completed)
        } catch is CancellationError {
            finish(id: id, status: .cancelled)
        } catch {
            updateRecord(id: id) { $0.failures.append(.init(id: UUID(), path: request.remoteRoot.path, reason: error.localizedDescription)) }
            finish(id: id, status: .completed)
        }
    }

    private func transferFiles(
        _ files: [DownloadOperation.PlannedFile],
        id: UUID,
        downloadFile: @escaping (String, URL) async throws -> Void
    ) async throws {
        for file in files {
            try Task.checkCancellation()
            do {
                _ = try await DownloadOperation.saveFile(file, downloadFile: downloadFile)
                updateRecord(id: id) { $0.completedCount += 1 }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                updateRecord(id: id) { $0.failures.append(.init(id: UUID(), path: file.remotePath, reason: error.localizedDescription)) }
            }
        }
    }

    private func reserveDestinationDirectory(_ requested: URL) -> URL {
        let parent = requested.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let unique = DownloadOperation.uniqueDestinationURL(in: parent, name: requested.lastPathComponent)
        try? FileManager.default.createDirectory(at: unique, withIntermediateDirectories: true)
        return unique
    }

    private func finish(id: UUID, status: DownloadRecord.Status) {
        updateRecord(id: id) { record in
            guard record.isActive else { return }
            record.status = status
        }
    }

    private func updateRecord(id: UUID, _ mutate: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        mutate(&records[index])
    }
}

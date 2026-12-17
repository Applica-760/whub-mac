import Foundation
import SwiftData
import Testing
import WhubClient
import WhubCore
@testable import whub

// DL-F-021：一括停止すると、指定した1回のDownloadに含まれるディレクトリ探索と転送をすべて止め、待機中の項目は開始しない。
// DL-F-022：一括停止すると、保存済みのファイルを残し、転送途中のファイルだけを削除する。
// - 例：Aは保存済み、Bは転送中、Cは待機中なら、停止後に残るのはAだけ。
// DL-F-023：同じProjectで別に開始したDownloadは、一括停止の影響を受けずに続く。
// 未作成：DL-F-021〜DL-F-023
@Suite @MainActor
struct DownloadStoreTests {
    // DL-F-018：Workspaceを切り替えても、開始時のHost、取得元、保存先のまま転送を続ける。
    // DL-F-025：Workspaceを切り替えても、アプリの起動中はそれまでのダウンロード履歴を保持する。
    @Test func continuesTransferAndKeepsHistoryAcrossWorkspaceSwitch() async throws {
        let (_, host) = try makeRemoteHost()
        let firstRoot = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app-a")
        let secondRoot = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app-b")
        let destination = try makeTempDirectory().appendingPathComponent("2026-12-16_14-30-05")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        let filesStore = FilesStore()
        filesStore.explorer.selectedLocation = firstRoot
        let rootEntries = try entries([("report.txt", "file")])
        let gate = AsyncGate()
        var started = false

        let id = filesStore.downloads.start(.init(
            projectName: "app-a",
            targets: [firstRoot.appending("report.txt")],
            remoteRoot: firstRoot,
            destinationDirectory: destination,
            listDirectory: { _ in rootEntries },
            downloadFile: { _, tempURL in
                started = true
                await gate.wait()
                try Data("from-app-a".utf8).write(to: tempURL)
            }
        ))

        try #require(await testEventually { started })
        filesStore.explorer.selectedLocation = secondRoot
        gate.release()
        try #require(await testEventually {
            filesStore.downloads.records.first { $0.id == id }?.status == .completed
        })

        // DL-F-018 基準：Workspace 切替後も開始時の保存先へ完走する。
        #expect(try Data(contentsOf: destination.appendingPathComponent("report.txt")) == Data("from-app-a".utf8))
        let record = try #require(filesStore.downloads.records.first { $0.id == id })
        #expect(record.projectName == "app-a")
        #expect(record.completedCount == 1 && record.totalCount == 1)

        // DL-F-025 基準：さらに Workspace を切り替えても履歴を保持する。
        filesStore.explorer.selectedLocation = firstRoot
        #expect(filesStore.downloads.records.map(\.id) == [id])
    }

    // DL-F-019：一部のファイルの取得や保存に失敗しても、残りのファイルの処理を続ける。
    // DL-F-020：通信が切れた場合は対象を失敗として記録し、自動で再試行しない。
    @Test func continuesRemainingFilesOnPartialFailureWithoutRetryingDisconnect() async throws {
        let (_, host) = try makeRemoteHost()
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app")
        let destination = try makeTempDirectory().appendingPathComponent("2026-12-16_14-30-05")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        let store = DownloadStore()
        let rootEntries = try entries([("a.txt", "file"), ("b.txt", "file"), ("c.txt", "file")])
        var attempts: [String: Int] = [:]

        let id = store.start(.init(
            projectName: "app",
            targets: [root.appending("a.txt"), root.appending("b.txt"), root.appending("c.txt")],
            remoteRoot: root,
            destinationDirectory: destination,
            listDirectory: { _ in rootEntries },
            downloadFile: { path, tempURL in
                attempts[path, default: 0] += 1
                if path == "b.txt" { throw URLError(.networkConnectionLost) }
                try Data(path.utf8).write(to: tempURL)
            }
        ))

        try #require(await testEventually { store.records.first { $0.id == id }?.status == .completed })
        let record = try #require(store.records.first { $0.id == id })

        // DL-F-019 基準：b.txt が失敗しても a.txt・c.txt は保存される。
        #expect(try Data(contentsOf: destination.appendingPathComponent("a.txt")) == Data("a.txt".utf8))
        #expect(try Data(contentsOf: destination.appendingPathComponent("c.txt")) == Data("c.txt".utf8))
        #expect(record.completedCount == 2 && record.totalCount == 3)

        // DL-F-020 基準：切断対象は失敗として記録し、再試行しない（試行回数1回）。
        #expect(attempts["b.txt"] == 1)
        #expect(record.failures.map(\.path) == ["b.txt"])
    }

    // DL-F-024：同じ項目を再び選んで取得すると、前回の履歴と保存済みファイルを保ち、新しい履歴と日時フォルダを作る。
    @Test func redownloadingCreatesNewHistoryAndFolderWhileKeepingPrevious() async throws {
        let (_, host) = try makeRemoteHost()
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app")
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let timestampDir = base.appendingPathComponent("2026-12-16_14-30-05")

        let store = DownloadStore()
        let rootEntries = try entries([("a.txt", "file"), ("b.txt", "file"), ("c.txt", "file")])
        var failB = true

        func run(targets: [String]) async throws -> DownloadRecord {
            let id = store.start(.init(
                projectName: "app",
                targets: targets.map { root.appending($0) },
                remoteRoot: root,
                destinationDirectory: timestampDir,
                listDirectory: { _ in rootEntries },
                downloadFile: { path, tempURL in
                    if failB && path == "b.txt" { throw URLError(.networkConnectionLost) }
                    try Data("data-\(path)".utf8).write(to: tempURL)
                }
            ))
            try #require(await testEventually { store.records.first { $0.id == id }?.status == .completed })
            return try #require(store.records.first { $0.id == id })
        }

        let first = try await run(targets: ["a.txt", "b.txt", "c.txt"])
        failB = false
        let retryB = try await run(targets: ["b.txt"])
        let retryAll = try await run(targets: ["a.txt", "b.txt", "c.txt"])

        // DL-F-024 基準：3件が独立履歴として残り、各回の保存先フォルダも別々に作られる。
        #expect(store.records.map(\.id) == [retryAll.id, retryB.id, first.id])
        #expect(Set([first.destinationURL, retryB.destinationURL, retryAll.destinationURL]).count == 3)
        #expect(first.failures.map(\.path) == ["b.txt"])
        #expect(try Data(contentsOf: first.destinationURL.appendingPathComponent("a.txt")) == Data("data-a.txt".utf8))
        #expect(try Data(contentsOf: retryB.destinationURL.appendingPathComponent("b.txt")) == Data("data-b.txt".utf8))
        #expect(retryAll.completedCount == 3 && retryAll.failures.isEmpty)
    }

    private func makeRemoteHost() throws -> (ModelContainer, RemoteHost) {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "remote", basePath: "/remote/base", hostname: "example", user: "dev", identityFile: ""
        )
        return (container, host)
    }

    private func makeTempDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/DownloadStoreTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func entries(_ items: [(String, String)]) throws -> [FilesAPI.FileEntry] {
        let data = try JSONSerialization.data(withJSONObject: items.map { ["name": $0.0, "kind": $0.1] })
        return try JSONDecoder().decode([FilesAPI.FileEntry].self, from: data)
    }
}

@MainActor
private final class AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

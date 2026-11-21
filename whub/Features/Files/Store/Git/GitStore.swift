import Combine
import Foundation
import SwiftData
import WhubGit
import WhubCore

@MainActor
final class GitStore: ObservableObject {
    @Published private(set) var changes: [URL: GitChange] = [:]
    @Published private(set) var headTree: String?
    @Published private(set) var rootURL: URL?
    @Published private(set) var errorMessage: String?
    @Published private(set) var diffChanges: [URL: GitChange] = [:]
    @Published private(set) var diffError: String?
    @Published private(set) var isLoadingDiff = false
    @Published private(set) var isRepository = false
    private var diffEnabled = false
    private(set) var managementDirectories: Set<URL> = []
    var onManagementDirectoriesChange: (() -> Void)?
    private var needsHeadTree = true
    private var requestID = 0
    private var refreshTask: Task<Void, Never>?

    private(set) var remoteGitStores: [FileLocation: RemoteGitStore] = [:]

    func remoteGit(for root: FileLocation, hosts: [RemoteHost], connections: RemoteConnectionStore,
                   servers: RemoteServerStore) -> RemoteGitStore? {
        guard case let .remote(hostID, _) = root,
              let host = hosts.first(where: { $0.persistentModelID == hostID }) else { return nil }
        if let store = remoteGitStores[root] { return store }
        let store = RemoteGitStore(root: root, host: host, connections: connections, servers: servers)
        remoteGitStores[root] = store
        return store
    }

    func releaseRemoteGit(for root: FileLocation) {
        remoteGitStores.removeValue(forKey: root)?.stop()
    }

    func handleFileChanges(_ event: FileWatcher.Event, worktreeChanged: Bool, root: URL) {
        guard case let .changed(changes) = event else {
            needsHeadTree = true
            refresh()
            return
        }
        let roots = [root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]
        let gitChanged = Git.needsStatusRefresh(
            changedPaths: changes.map(\.path), worktreeRoots: roots, managementDirectories: managementDirectories
        )
        if gitChanged { needsHeadTree = true }
        if worktreeChanged || gitChanged { refresh() }
    }

    func setRoot(_ url: URL?) {
        if rootURL != url {
            reset()
            rootURL = url
        }
        errorMessage = nil
    }

    func reset() {
        requestID += 1
        rootURL = nil
        needsHeadTree = true
        headTree = nil
        managementDirectories = []
        changes = [:]
        errorMessage = nil
        diffChanges = [:]
        diffError = nil
        isLoadingDiff = false
        isRepository = false
    }

    func stop() {
        requestID += 1
        rootURL = nil
        onManagementDirectoriesChange = nil
        isLoadingDiff = false
    }

    func setDiffEnabled(_ enabled: Bool) {
        guard diffEnabled != enabled else { return }
        diffEnabled = enabled
        if !enabled { diffChanges = [:]; diffError = nil; isLoadingDiff = false }
        refresh()
    }

    func managesStatus(for fileURL: URL) -> Bool {
        guard let rootURL else { return false }
        let roots = [rootURL.standardizedFileURL.path, rootURL.resolvingSymlinksInPath().path]
        let paths = [fileURL.standardizedFileURL.path, fileURL.resolvingSymlinksInPath().path]
        return paths.contains { path in roots.contains { path == $0 || path.hasPrefix($0 + "/") } }
    }

    func refresh() {
        guard rootURL != nil else { return }
        if diffEnabled { isLoadingDiff = true }
        requestID += 1
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in await self?.load() }
    }

    private func load() async {
        defer { refreshTask = nil }
        while let url = rootURL {
            let requestID = requestID
            func isCurrent() -> Bool { rootURL == url && self.requestID == requestID }
            do {
                let directories = try await Git.managementDirectories(at: url)
                guard isCurrent() else { continue }
                managementDirectories = directories
                onManagementDirectoriesChange?()
                if needsHeadTree {
                    let tree = try await Git.headTree(at: url)
                    guard isCurrent() else { continue }
                    needsHeadTree = false
                    if headTree != tree { headTree = tree }
                }
                let loaded = try await Git.changes(at: url)
                guard isCurrent() else { continue }
                changes = loaded
                errorMessage = nil
                isRepository = true
                if diffEnabled {
                    do {
                        let diffs = try await Git.fileChanges(at: url)
                        guard isCurrent() else { continue }
                        diffChanges = diffs
                        diffError = nil
                    } catch {
                        guard isCurrent() else { continue }
                        diffChanges = [:]
                        diffError = error.localizedDescription
                    }
                }
            } catch GitError.notRepository {
                guard isCurrent() else { continue }
                managementDirectories = []
                onManagementDirectoriesChange?()
                changes = [:]
                errorMessage = nil
                diffChanges = [:]
                diffError = nil
                isRepository = false
            } catch {
                guard isCurrent() else { continue }
                changes = [:]
                errorMessage = error.localizedDescription
                diffChanges = [:]
                diffError = error.localizedDescription
            }
            isLoadingDiff = false
            break
        }
    }

    func refreshStatus(for fileURL: URL) async throws {
        guard !managesStatus(for: fileURL) else { return }
        do {
            let loaded = try await Git.changes(at: fileURL.deletingLastPathComponent())
            guard !Task.isCancelled else { return }
            if !managesStatus(for: fileURL) {
                changes[fileURL.standardizedFileURL] = loaded[fileURL.standardizedFileURL]
            }
        } catch GitError.notRepository {
            clearStatus(for: fileURL)
            throw GitError.notRepository
        }
    }

    func clearStatus(for fileURL: URL) {
        guard !Task.isCancelled, !managesStatus(for: fileURL) else { return }
        changes.removeValue(forKey: fileURL.standardizedFileURL)
    }
}

@MainActor
final class GitLineStore: ObservableObject {
    struct Baseline: Equatable {
        let location: FileLocation
        let source: String
    }

    @Published private(set) var baseline: Baseline?
    @Published private(set) var errorMessage: String?
    @Published private var hunks: [LineDiffHunk] = []
    @Published private(set) var isActive = false
    @Published private(set) var isLoadingBaseline = false
    private var diffSource: String?
    private var updateID = UUID()
    private var loadID = UUID()
    private let calculation = DiffCalculation<[LineDiffHunk]>()

    func hunks(for location: FileLocation, source: String) -> [LineDiffHunk] {
        isActive && !isLoadingBaseline && baseline?.location == location && diffSource == source ? hunks : []
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            calculation.cancel()
            updateID = UUID()
            loadID = UUID()
            isLoadingBaseline = false
        }
    }

    func setBaseline(location: FileLocation, source: String?) {
        let next = source.map { Baseline(location: location, source: $0) }
        guard baseline != next else { return }
        calculation.cancel()
        updateID = UUID()
        baseline = next
        diffSource = nil
        hunks = []
    }

    func load(fileURL: URL, gitStore: GitStore) async {
        guard isActive, !Task.isCancelled else { return }
        let loadID = UUID()
        self.loadID = loadID
        calculation.cancel()
        updateID = UUID()
        isLoadingBaseline = true
        errorMessage = nil
        defer {
            if self.loadID == loadID { isLoadingBaseline = false }
        }
        do {
            let loaded = try await Git.baselineText(at: fileURL)
            guard !Task.isCancelled, self.loadID == loadID else { return }
            setBaseline(location: .local(fileURL), source: loaded)
            try await gitStore.refreshStatus(for: fileURL)
        } catch GitError.notRepository {
            guard !Task.isCancelled, self.loadID == loadID else { return }
            setBaseline(location: .local(fileURL), source: nil)
            gitStore.clearStatus(for: fileURL)
        } catch {
            guard !Task.isCancelled, self.loadID == loadID else { return }
            setBaseline(location: .local(fileURL), source: nil)
            errorMessage = error.localizedDescription
        }
    }

    func update(source: String) async {
        guard isActive, !Task.isCancelled else { return }
        let updateID = UUID()
        self.updateID = updateID
        calculation.cancel()
        guard !isLoadingBaseline, let baseline, diffSource != source else { return }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        guard self.updateID == updateID, self.baseline == baseline else { return }
        do {
            let loaded = try await calculation.run {
                try Git.diff(from: baseline.source, to: source, checkCancellation: { try Task.checkCancellation() })
            }
            guard !Task.isCancelled, self.updateID == updateID, self.baseline == baseline else { return }
            diffSource = source
            hunks = loaded
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

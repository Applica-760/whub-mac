import Combine
import Foundation
import SwiftData
import WhubClient
import WhubCore

@MainActor
final class FilesStore: ObservableObject {
    let explorer = ExplorerStore()
    let downloads = DownloadStore()
    @Published private(set) var activeEditor = EditorStore()
    private var editorsByWorkspace: [FileLocation?: EditorStore] = [:]
    private var workspaceChanges: AnyCancellable?
    let git = GitStore()
    @Published private(set) var refreshID = 0
    private var rootChanges: AnyCancellable?
    private var isCommittingRemoteName = false
    private var remoteFileOperation: FileLocation?

    init() {
        editorsByWorkspace[nil] = activeEditor
        workspaceChanges = explorer.$selectedLocation.removeDuplicates().sink { [weak self] workspace in
            guard let self else { return }
            if let editor = editorsByWorkspace[workspace] {
                activeEditor = editor
            } else {
                let editor = EditorStore()
                editorsByWorkspace[workspace] = editor
                activeEditor = editor
            }
        }
        rootChanges = explorer.localTree.$rootURL.removeDuplicates().sink { [weak self] root in
            guard let self else { return }
            git.setRoot(root)
            git.refresh()
        }
        git.onManagementDirectoriesChange = { [weak self] in
            guard let self else { return }
            explorer.localTree.managementDirectories = git.managementDirectories
        }
        explorer.localTree.onChanges = { [weak self] event, worktreeChanged in
            guard let self, let root = explorer.rootURL else { return }
            git.handleFileChanges(event, worktreeChanged: worktreeChanged, root: root)
        }
    }

    func checkForExternalChanges() {
        activeEditor.checkForExternalChanges()
        explorer.refresh()
        git.refresh()
    }

    func refresh() {
        refreshID += 1
        activeEditor.refresh()
        git.refresh()
        if let root = explorer.selectedLocation { git.remoteGitStores[root]?.refresh() }
    }

    func openTemporaryTab(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore) {
        guard !isInRemoteFileOperation(location) else { return }
        activeEditor.openTemporaryTab(location, hosts: hosts, connections: connections, servers: servers, root: explorer.treeLocation)
    }

    func open(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore, root: FileLocation? = nil) {
        guard !isInRemoteFileOperation(location) else { return }
        activeEditor.open(location, hosts: hosts, connections: connections, servers: servers, root: root ?? explorer.treeLocation)
    }

    func openLocalLink(_ url: URL, host: LocalHost?, connections: RemoteConnectionStore, servers: RemoteServerStore) {
        if let host {
            let project = explorer.projects.first {
                $0.host.persistentModelID == host.persistentModelID && url.path.hasPrefix($0.path + "/")
            }
            let root = project.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
                ?? explorer.worktreeURLs.first { url.path.hasPrefix($0.path + "/") }
                ?? URL(fileURLWithPath: host.basePath, isDirectory: true)
            explorer.selectedLocation = .local(root)
        }
        let location = FileLocation.local(url)
        open(location, hosts: [], connections: connections, servers: servers)
        explorer.revealInTree(location)
    }

    func openRemoteLink(_ path: String, host: RemoteHost, connections: RemoteConnectionStore, servers: RemoteServerStore) {
        let hostID = host.persistentModelID
        let location = FileLocation.remote(hostID: hostID, path: path)
        let workspace = explorer.locations.filter { candidate in
            guard case let .remote(candidateHostID, root) = candidate, candidateHostID == hostID else { return false }
            return path.hasPrefix(root == "/" ? "/" : root + "/")
        }.max { $0.path.count < $1.path.count }
        explorer.selectedLocation = workspace ?? .remote(hostID: hostID, path: host.basePath)
        open(location, hosts: [host], connections: connections, servers: servers, root: location.parent)
        explorer.revealInTree(location)
    }

    func openDiff(_ location: FileLocation, temporary: Bool = false) {
        guard !isInRemoteFileOperation(location) else { return }
        activeEditor.openDiff(location, temporary: temporary)
    }

    func toggleDiff(_ location: FileLocation? = nil, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore) {
        guard let target = location ?? activeEditor.selectedTab, !isInRemoteFileOperation(target) else { return }
        activeEditor.toggleDiff(target, hosts: hosts, connections: connections, servers: servers, root: explorer.treeLocation)
    }

    func openMarkdownPreview(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore,
                             servers: RemoteServerStore) {
        guard !isInRemoteFileOperation(location) else { return }
        activeEditor.openMarkdownPreview(location, hosts: hosts, connections: connections, servers: servers,
                                         root: explorer.treeLocation)
    }

    enum OperationError: LocalizedError {
        case editing(String)
        case operationInProgress
        case missingLocalBasePath

        var errorDescription: String? {
            switch self {
            case let .editing(name): "\(name)は未保存・入力中・保存中です。保存してから操作してください。"
            case .operationInProgress: "リモートファイルの操作中です。"
            case .missingLocalBasePath: "ローカルのBasePathが設定されていません。"
            }
        }
    }

    func commitName() throws {
        guard let edit = explorer.nameEdit else { return }
        guard let target = edit.target.localURL else { return }
        switch edit.operation {
        case .rename: try rename(target, to: edit.name)
        case .newFile: try create(in: target, name: edit.name, isDirectory: false)
        case .newFolder: try create(in: target, name: edit.name, isDirectory: true)
        }
        explorer.cancelNameEditing()
    }

    func commitRemoteName(hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore) async throws {
        guard !isCommittingRemoteName, let edit = explorer.nameEdit else { return }
        isCommittingRemoteName = true
        defer { isCommittingRemoteName = false }
        let target = edit.target
        let name = edit.name
        try FileOperation.validateName(name)
        if edit.operation == .rename, name == target.name { explorer.cancelNameEditing(); return }
        let affected = edit.operation == .rename ? try editableTabs(under: target) : []
        let locked = try edit.operation == .rename ? beginRemoteFileOperation(target, affected: affected) : []
        defer { if edit.operation == .rename { endRemoteFileOperation(locked) } }
        try await FileOperation.commitRemoteName(edit.operation, target: target, name: name,
                                                 selectedRoot: explorer.selectedLocation, hosts: hosts,
                                                 connections: connections, servers: servers)
        for (editor, tab) in affected { editor.closeAfterFileOperation(tab) }
        explorer.finishNameEditing(edit)
        refreshID += 1
        if let root = explorer.selectedLocation { git.remoteGitStores[root]?.refresh() }
    }

    func trashRemote(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore) async throws {
        let affected = try editableTabs(under: location)
        let locked = try beginRemoteFileOperation(location, affected: affected)
        defer { endRemoteFileOperation(locked) }
        try await FileOperation.trashRemote(location, selectedRoot: explorer.selectedLocation, hosts: hosts,
                                            connections: connections, servers: servers)
        for (editor, tab) in affected { editor.closeAfterFileOperation(tab) }
        refreshID += 1
        if let root = explorer.selectedLocation { git.remoteGitStores[root]?.refresh() }
    }

    private func isInRemoteFileOperation(_ location: FileLocation) -> Bool {
        guard let target = remoteFileOperation,
              case let .remote(host, path) = target, case let .remote(otherHost, otherPath) = location else { return false }
        return host == otherHost && (otherPath == path || otherPath.hasPrefix(path == "/" ? "/" : path + "/"))
    }

    private func beginRemoteFileOperation(_ location: FileLocation, affected: [(EditorStore, FileLocation)]) throws -> [EditorStore.FileOperationLock] {
        guard remoteFileOperation == nil else { throw OperationError.operationInProgress }
        remoteFileOperation = location
        return affected.map { editor, tab in editor.lockForFileOperation(tab) }
    }

    private func endRemoteFileOperation(_ locks: [EditorStore.FileOperationLock]) {
        for lock in locks { lock.unlock() }
        remoteFileOperation = nil
    }

    private func editableTabs(under location: FileLocation) throws -> [(EditorStore, FileLocation)] {
        var affected: [(EditorStore, FileLocation)] = []
        for editor in editorsByWorkspace.values {
            do { affected += try editor.tabsForFileOperation(under: location).map { (editor, $0) } }
            catch let EditorStore.FileOperationError.editing(name) { throw OperationError.editing(name) }
        }
        return affected
    }

    func create(in directory: URL, name: String, isDirectory: Bool) throws {
        try FileOperation.create(in: directory, name: name, isDirectory: isDirectory)
        checkForExternalChanges()
    }

    func rename(_ url: URL, to name: String) throws {
        let affected = try editableTabs(under: .local(url))
        if name == url.lastPathComponent { return }
        try FileOperation.rename(url, to: name)
        for (editor, tab) in affected { editor.close(tab) }
        checkForExternalChanges()
    }

    func move(_ url: URL, to directory: URL) throws {
        let affected = try editableTabs(under: .local(url))
        try FileOperation.move(url, to: directory)
        for (editor, tab) in affected { editor.close(tab) }
        checkForExternalChanges()
    }

    func moveRemote(_ location: FileLocation, to directory: FileLocation, hosts: [WhubCore.Host],
                    connections: RemoteConnectionStore, servers: RemoteServerStore) async throws {
        let affected = try editableTabs(under: location)
        let locked = try beginRemoteFileOperation(location, affected: affected)
        defer { endRemoteFileOperation(locked) }
        try await FileOperation.moveRemote(location, to: directory, selectedRoot: explorer.selectedLocation,
                                           hosts: hosts, connections: connections, servers: servers)
        for (editor, tab) in affected { editor.closeAfterFileOperation(tab) }
        refreshID += 1
        if let root = explorer.selectedLocation { git.remoteGitStores[root]?.refresh() }
    }

    @discardableResult
    func downloadRemote(
        _ targets: [FileLocation],
        projects: [Project],
        hosts: [WhubCore.Host],
        connections: RemoteConnectionStore,
        servers: RemoteServerStore
    ) throws -> UUID {
        guard let remoteRoot = explorer.selectedLocation,
              case let .remote(hostID, rootPath) = remoteRoot,
              let host = hosts.compactMap({ $0 as? RemoteHost }).first(where: { $0.persistentModelID == hostID }),
              let connection = connections.connection(for: host) else {
            throw SSHError.disconnected
        }
        guard let localBasePath = explorer.localBasePath else {
            throw OperationError.missingLocalBasePath
        }
        guard let destinationDirectory = DownloadOperation.downloadDirectory(
            localBasePath: localBasePath,
            remoteRoot: remoteRoot,
            projects: projects
        ) else {
            throw WhubClientError.invalidPath
        }
        let projectName = destinationDirectory.deletingLastPathComponent().lastPathComponent
        let serverURL = servers.configuredURL(for: host)
        func resolveClient() async throws -> WhubClient {
            guard connections.connection(for: host) === connection,
                  servers.configuredURL(for: host) == serverURL else {
                throw SSHError.disconnected
            }
            return try await servers.client(for: host)
        }
        return downloads.start(.init(
            projectName: projectName,
            targets: targets,
            remoteRoot: remoteRoot,
            destinationDirectory: destinationDirectory,
            listDirectory: { path in
                try await resolveClient().files.listDirectory(root: rootPath, path: path)
            },
            downloadFile: { path, tempURL in
                try await resolveClient().files.download(root: rootPath, path: path, to: tempURL)
            }
        ))
    }

    @discardableResult
    func trash(_ url: URL) throws -> URL? {
        let affected = try editableTabs(under: .local(url))
        let result = try FileOperation.trash(url)
        for (editor, tab) in affected { editor.close(tab) }
        checkForExternalChanges()
        return result
    }

}

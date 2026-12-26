import Combine
import Foundation
import WhubCore

final class EditorStore: ObservableObject {
    @Published private(set) var tabs: [FileLocation] = []
    @Published private(set) var selectedTab: FileLocation?
    @Published private(set) var temporaryTab: FileLocation?
    @Published private(set) var diffLocations: Set<FileLocation> = []
    @Published private var requestedMarkdownPreviews: Set<FileLocation> = []
    let local = LocalEditorStore()
    let remote = RemoteEditorStore()
    private var changes: AnyCancellable?
    private var isClosing = false

    init() {
        changes = Publishers.Merge(local.objectWillChange, remote.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func isShowingDiff(_ location: FileLocation) -> Bool {
        diffLocations.contains(normalized(location))
    }

    func open(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore, root: FileLocation? = nil) {
        let location = normalized(location)
        prepare(location, hosts: hosts, connections: connections, servers: servers, root: root)
        hideDiff(location)
        open(location)
    }

    func open(_ tab: FileLocation) {
        let tab = normalized(tab)
        guard isPrepared(tab) else { return }
        if !tabs.contains(tab) {
            tabs.append(tab)
        }
        selectedTab = tab
        if temporaryTab == tab { temporaryTab = nil }
    }

    func didEdit(_ location: FileLocation) {
        let location = normalized(location)
        if temporaryTab == location { open(location) }
    }

    func openTemporaryTab(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore, root: FileLocation? = nil) {
        let location = normalized(location)
        prepare(location, hosts: hosts, connections: connections, servers: servers, root: root)
        hideDiff(location)
        openTemporaryTab(location)
    }

    func openTemporaryTab(_ tab: FileLocation) {
        let tab = normalized(tab)
        guard isPrepared(tab) else { return }
        if tabs.contains(tab) && temporaryTab != tab {
            selectedTab = tab
            return
        }
        if let previous = temporaryTab, previous != tab,
           file(for: previous)?.hasUnsavedChanges == true || file(for: previous)?.editorViews.hasMarkedText == true
            || local.fileStores[previous]?.isSaving == true
            || remote.fileStores[previous]?.needsCloseConfirmation == true {
            temporaryTab = nil
        }
        if let temporaryTab, let index = tabs.firstIndex(of: temporaryTab) {
            if temporaryTab != tab {
                release(temporaryTab)
            }
            tabs[index] = tab
        } else if !tabs.contains(tab) {
            tabs.append(tab)
        }
        temporaryTab = tab
        selectedTab = tab
    }

    func select(_ tab: FileLocation) {
        let tab = normalized(tab)
        guard tabs.contains(tab) else { return }
        selectedTab = tab
    }

    func move(_ tab: FileLocation, before target: FileLocation?) {
        let tab = normalized(tab)
        let target = target.map(normalized)
        guard let reordered = reorderedTabs(tabs, moving: tab, before: target, identifiedBy: \.self)
        else { return }
        tabs = reordered
        if temporaryTab == tab { temporaryTab = nil }
    }

    func openDiff(_ location: FileLocation, temporary: Bool = false) {
        let location = normalized(location)
        showDiff(location)
        if temporary { openTemporaryTab(location) }
        else { open(location) }
    }

    func toggleDiff(_ location: FileLocation? = nil, hosts: [WhubCore.Host], connections: RemoteConnectionStore,
                    servers: RemoteServerStore, root: FileLocation? = nil) {
        guard let target = (location ?? selectedTab).map(normalized), tabs.contains(target) else { return }
        if diffLocations.contains(target) {
            prepare(target, hosts: hosts, connections: connections, servers: servers, root: root)
            hideDiff(target)
        } else {
            showDiff(target)
        }
        selectedTab = target
    }

    func openMarkdownPreview(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore,
                             servers: RemoteServerStore, root: FileLocation? = nil) {
        let location = normalized(location)
        guard location.kind.isMarkdown else { return }
        open(location, hosts: hosts, connections: connections, servers: servers, root: root)
        setMarkdownPreviewVisible(true, for: location)
    }

    var markdownPreviews: Set<FileLocation> {
        requestedMarkdownPreviews.filter { location in
            guard let file = local.fileStores[location], !file.isLoading else { return true }
            if case .text = file.document.content { return true }
            return false
        }
    }

    func setMarkdownPreviewVisible(_ visible: Bool, for location: FileLocation) {
        let location = normalized(location)
        if visible {
            guard location.kind.isMarkdown, tabs.contains(location) else { return }
            requestedMarkdownPreviews.insert(location)
        } else {
            requestedMarkdownPreviews.remove(location)
        }
    }

    private func showDiff(_ location: FileLocation) {
        if let url = location.localURL { local.loadDiff(at: url) }
        diffLocations.insert(location)
    }

    private func hideDiff(_ location: FileLocation) {
        diffLocations.remove(location)
        if let url = location.localURL { local.closeDiff(at: url) }
    }

    private func normalized(_ location: FileLocation) -> FileLocation {
        guard let url = location.localURL else { return location }
        return .local(url.standardizedFileURL)
    }

    private func prepare(_ location: FileLocation, hosts: [WhubCore.Host], connections: RemoteConnectionStore, servers: RemoteServerStore, root: FileLocation? = nil) {
        switch location {
        case .local:
            local.load(location)
        case .remote:
            remote.load(location, root: root,
                               hosts: hosts.compactMap { $0 as? RemoteHost }, connections: connections, servers: servers)
        }
    }

    func file(for location: FileLocation) -> EditContentStore? {
        let location = normalized(location)
        if let file = local.fileStores[location] { return file.isLoading ? nil : file.document }
        return remote.file(for: location)
    }

    func refresh() {
        remote.refresh()
        local.refresh()
    }

    func checkForExternalChanges() {
        local.checkForExternalChanges()
        local.refreshDiffs()
    }

    struct FileOperationLock {
        fileprivate let files: [RemoteFileStore]

        func unlock() {
            for file in files { file.isFileOperationLocked = false }
        }
    }

    func lockForFileOperation(_ tab: FileLocation) -> FileOperationLock {
        let files = remote.fileStores[normalized(tab)].map { [$0] } ?? []
        for file in files { file.isFileOperationLocked = true }
        return FileOperationLock(files: files)
    }

    enum FileOperationError: Error {
        case editing(String)
    }

    func tabsForFileOperation(under location: FileLocation) throws -> [FileLocation] {
        return try tabs.filter { target in
            let matches: Bool
            switch (location, target) {
            case let (.local(root), .local(url)):
                let roots = [root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]
                let paths = [url.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
                matches = paths.contains { path in roots.contains { path == $0 || path.hasPrefix($0 + "/") } }
            case let (.remote(hostID, path), .remote(targetHost, targetPath)):
                matches = targetHost == hostID && (targetPath == path || targetPath.hasPrefix(path + "/"))
            default: matches = false
            }
            guard matches else { return false }
            if local.fileStores[target]?.blocksFileOperation == true || remote.fileStores[target]?.needsCloseConfirmation == true {
                throw FileOperationError.editing(target.name)
            }
            return true
        }
    }

    func close(_ tab: FileLocation, choice: EditorDialogs.CloseChoice? = nil) {
        let tab = normalized(tab)
        guard !isClosing, tabs.contains(tab) else { return }
        isClosing = true
        if let remoteFile = remote.fileStores[tab], remoteFile.needsCloseConfirmation {
            Task { @MainActor in
                defer { isClosing = false }
                guard await remoteFile.confirmClose(choice: choice) else { return }
                finishClose(tab)
            }
            return
        }
        if let localFile = local.fileStores[tab], localFile.blocksFileOperation {
            Task { @MainActor in
                defer { isClosing = false }
                guard await localFile.confirmClose(choice: choice) else { return }
                finishClose(tab)
            }
            return
        }
        defer { isClosing = false }
        finishClose(tab)
    }

    private func finishClose(_ tab: FileLocation) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: index)
        release(tab)
        if temporaryTab == tab { temporaryTab = nil }
        guard selectedTab == tab else { return }
        selectedTab = index < tabs.count ? tabs[index] : tabs.last
    }

    func closeAfterFileOperation(_ tab: FileLocation) {
        finishClose(normalized(tab))
    }

    private func isPrepared(_ tab: FileLocation) -> Bool {
        if local.fileStores[tab] != nil || remote.states[tab] != nil { return true }
        guard diffLocations.contains(tab) else { return false }
        if case .remote = tab { return true }
        return tab.localURL.map { local.diffStores[$0] != nil } ?? false
    }

    private func release(_ tab: FileLocation) {
        hideDiff(tab)
        requestedMarkdownPreviews.remove(tab)
        local.close(tab)
        remote.close(tab)
    }

}

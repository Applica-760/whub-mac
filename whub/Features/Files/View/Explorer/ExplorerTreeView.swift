import Combine
import AppKit
import SwiftUI
import WhubGit

struct RemoteTreeGitView<Content: View>: View {
    @ObservedObject var git: RemoteGitStore
    let content: ([FileLocation: GitChange]) -> Content
    @State private var usageID = UUID()
    @Environment(\.isRetainedPageActive) private var isActive
    @Environment(\.retainedPageActivity) private var activity

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = git.watchError {
                Text(error).foregroundStyle(.secondary).padding(.horizontal)
                Button("再試行") { git.retry() }.padding(.horizontal)
            } else if let error = git.errorMessage {
                Text(error).foregroundStyle(.secondary).padding(.horizontal)
            }
            content(git.fileChanges)
        }
        .onReceive(activity?.isActive.eraseToAnyPublisher() ?? Just(isActive).eraseToAnyPublisher()) {
            git.setUsage(id: usageID, listVisible: $0, visibleDiffPaths: [])
        }
        .onDisappear { git.setUsage(id: usageID, listVisible: false, visibleDiffPaths: []) }
    }
}

struct ExplorerTreeView: View {
    @ObservedObject var store: ExplorerStore
    @ObservedObject var gitStore: GitStore
    @ObservedObject var editor: EditorStore
    var remoteChanges: [FileLocation: GitChange] = [:]
    let focus: ExplorerFocusNavigation
    let onOpenTemporaryTab: (FileLocation) -> Void
    let onFileOpen: (FileLocation) -> Void
    let onShowDiff: (FileLocation) -> Void
    var onAction: (ExplorerContextMenu.Action, FileLocation) -> Void = { _, _ in }
    var onDownload: (([FileLocation]) -> Void)?
    var onCommitName: () throws -> Void = {}
    var onMove: ([FileLocation], FileLocation) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let message = store.errorMessage {
                Text(message)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding()
            } else {
                if let message = gitStore.errorMessage {
                    Text(message).foregroundStyle(.secondary).padding(.horizontal)
                }
                if let message = store.watchError {
                    Text(message).foregroundStyle(.orange).padding(.horizontal)
                }
                if let message = store.directoryErrorMessage {
                    Text(message).foregroundStyle(.secondary).padding(.horizontal)
                }
                if case .remote = store.selectedLocation {
                    RemoteFileTreeStatusView(states: store.remoteTree.states)
                }
                ExplorerOutlineView(
                    store: store, basePath: store.treeBasePath, gitChanges: gitStore.changes, remoteChanges: remoteChanges,
                    activeTab: editor.selectedTab, focus: focus,
                    onOpenTemporaryTab: onOpenTemporaryTab, onFileOpen: onFileOpen, onShowDiff: onShowDiff,
                    onAction: onAction, onDownload: onDownload, onCommitName: onCommitName, onMove: onMove
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ExplorerOutlineView: NSViewRepresentable {
    @ObservedObject var store: ExplorerStore
    let basePath: String?
    let gitChanges: [URL: GitChange]
    let remoteChanges: [FileLocation: GitChange]
    let activeTab: EditorTab?
    let focus: ExplorerFocusNavigation
    let onOpenTemporaryTab: (FileLocation) -> Void
    let onFileOpen: (FileLocation) -> Void
    let onShowDiff: (FileLocation) -> Void
    var onAction: (ExplorerContextMenu.Action, FileLocation) -> Void = { _, _ in }
    var onDownload: (([FileLocation]) -> Void)?
    var onCommitName: () throws -> Void = {}
    var onMove: ([FileLocation], FileLocation) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, onOpenTemporaryTab: onOpenTemporaryTab, onFileOpen: onFileOpen)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outlineView = FileOutlineControl()
        outlineView.style = .sourceList
        outlineView.backgroundColor = .clear
        outlineView.autoresizingMask = [.width]
        outlineView.allowsEmptySelection = true
        outlineView.allowsMultipleSelection = true
        outlineView.registerForDraggedTypes([Coordinator.dragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.store = store
        outlineView.onShowDiff = onShowDiff
        outlineView.onAction = onAction
        outlineView.onDownload = onDownload
        outlineView.onOpenSelection = { [weak coordinator = context.coordinator] in
            coordinator?.openSelection()
        }
        outlineView.onSelectContextRow = { [weak coordinator = context.coordinator, weak outlineView] row in
            guard let coordinator, let outlineView else { return }
            coordinator.selectContextRow(row, in: outlineView)
        }
        focus.attachList(outlineView)
        outlineView.onEdit = { [weak coordinator = context.coordinator] action, item in
            coordinator?.beginEditing(action, item: item)
        }
        context.coordinator.onCommitName = onCommitName
        context.coordinator.onMove = onMove
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.autoresizesOutlineColumn = false
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.intercellSpacing = .zero
        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        outlineView.target = context.coordinator
        outlineView.doubleAction = #selector(Coordinator.openSelectedFile(_:))
        context.coordinator.outlineView = outlineView
        context.coordinator.update(basePath: basePath, gitChanges: gitChanges, remoteChanges: remoteChanges, activeTab: activeTab)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        focus.list = scrollView.documentView as? NSTableView
        (scrollView.documentView as? FileOutlineControl)?.onShowDiff = onShowDiff
        (scrollView.documentView as? FileOutlineControl)?.onAction = onAction
        (scrollView.documentView as? FileOutlineControl)?.onDownload = onDownload
        context.coordinator.onCommitName = onCommitName
        context.coordinator.onMove = onMove
        context.coordinator.onOpenTemporaryTab = onOpenTemporaryTab
        context.coordinator.onFileOpen = onFileOpen
        context.coordinator.update(basePath: basePath, gitChanges: gitChanges, remoteChanges: remoteChanges, activeTab: activeTab)
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
        static let dragType = NSPasteboard.PasteboardType("com.whub.explorer-item")
        weak var outlineView: NSOutlineView?
        var onOpenTemporaryTab: (FileLocation) -> Void
        var onFileOpen: (FileLocation) -> Void
        private let store: ExplorerStore
        private var renderedRevision: Int?
        private var renderedEditingItem: ExplorerItem?
        private var renderedRootLocation: FileLocation?
        private var renderedExpansionRevision = -1
        private var isRestoring = false
        private var activeLocation: FileLocation?
        private var needsActiveSelection = false
        var onCommitName: () throws -> Void = {}
        var onMove: ([FileLocation], FileLocation) -> Void = { _, _ in }

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard nameEdit == nil, let item = item as? ExplorerItem, !store.isUnavailable(item) else { return nil }
            (outlineView as? FileOutlineControl)?.dragStarted = true
            let pasteboard = NSPasteboardItem()
            pasteboard.setString(item.location.path, forType: Self.dragType)
            return pasteboard
        }

        private func dropLocations(_ info: NSDraggingInfo, outlineView: NSOutlineView, item: Any?) -> ([FileLocation], FileLocation)? {
            guard (info.draggingSource as? NSOutlineView) === outlineView, nameEdit == nil,
                  let root = store.treeLocation else { return nil }
            let destination: FileLocation
            if let item {
                guard let folder = item as? ExplorerItem, folder.isDirectory, !store.isUnavailable(folder) else { return nil }
                destination = folder.location
            } else { destination = root }
            let locations = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { pasteboard -> FileLocation? in
                guard let path = pasteboard.string(forType: Self.dragType) else { return nil }
                switch root {
                case .local: return .local(URL(fileURLWithPath: path))
                case let .remote(hostID, _): return .remote(hostID: hostID, path: path)
                }
            }
            guard !locations.isEmpty, locations.allSatisfy({ location in
                location.parent != destination && location != destination && !destination.path.hasPrefix(location.path + "/")
            }) else { return nil }
            return (locations, destination)
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                         proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            guard dropLocations(info, outlineView: outlineView, item: item) != nil else { return [] }
            outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                         item: Any?, childIndex index: Int) -> Bool {
            guard let (locations, destination) = dropLocations(info, outlineView: outlineView, item: item) else { return false }
            onMove(locations, destination)
            return true
        }
        private var nameEdit: ExplorerStore.NameEdit? { store.nameEdit }

        func selectContextRow(_ row: Int, in outlineView: NSOutlineView) {
            isRestoring = true
            defer { isRestoring = false }
            outlineView.window?.makeFirstResponder(outlineView)
            guard !outlineView.isRowSelected(row) else { return }
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }

        func beginEditing(_ operation: ExplorerStore.NameEdit.Operation, item: ExplorerItem) {
            guard let outlineView else { return }
            if nameEdit != nil { focusName(); return }
            store.beginNameEditing(operation, item: item, parent: outlineView.parent(forItem: item) as? ExplorerItem)
            guard let edit = nameEdit else { return }
            updateNameEditingDisplay()
            let row = outlineView.row(forItem: edit.item)
            if row >= 0 { outlineView.scrollRowToVisible(row) }
            focusName()
        }

        private func focusName() {
            guard let outlineView, let edit = nameEdit else { return }
            let row = outlineView.row(forItem: edit.item)
            guard row >= 0, let field = (outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? ExplorerItemView)?.nameField else { return }
            field.selectText(nil)
        }

        func commitName(_ name: String) throws {
            guard nameEdit != nil else { return }
            store.updateName(name)
            try onCommitName()
            updateNameEditingDisplay()
        }

        func cancelEditing() {
            guard nameEdit != nil else { return }
            store.cancelNameEditing()
            updateNameEditingDisplay()
        }

        private func updateNameEditingDisplay() {
            guard let outlineView, renderedEditingItem !== nameEdit?.item else { return }
            renderedEditingItem = nameEdit?.item
            isRestoring = true
            defer { isRestoring = false }
            if nameEdit == nil {
                renderedRevision = nil
                outlineView.window?.makeFirstResponder(outlineView)
            }
            outlineView.reloadData()
            if let parent = nameEdit?.parent { outlineView.expandItem(parent) }
            updateColumnWidth()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            store.updateName(field.stringValue)
            updateColumnWidth()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelEditing()
                return true
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)),
                  let field = control as? NSTextField else { return false }
            do { try commitName(field.stringValue) }
            catch {
                EditorDialogs.show(error: error)
                focusName()
            }
            return true
        }

        init(store: ExplorerStore, onOpenTemporaryTab: @escaping (FileLocation) -> Void, onFileOpen: @escaping (FileLocation) -> Void) {
            self.store = store
            self.onOpenTemporaryTab = onOpenTemporaryTab
            self.onFileOpen = onFileOpen
        }

        func update(basePath: String?, gitChanges: [URL: GitChange], remoteChanges: [FileLocation: GitChange] = [:],
                    activeTab: EditorTab? = nil) {
            guard let outlineView else { return }
            let location: FileLocation?
            switch activeTab {
            case let .file(value), let .diff(value): location = value
            case nil: location = nil
            }
            if activeLocation != location {
                activeLocation = location
                needsActiveSelection = location != nil
            }
            (outlineView as? FileOutlineControl)?.basePath = basePath
            let rootChanged = renderedRootLocation != store.treeLocation
            updateNameEditingDisplay()
            if nameEdit != nil { return }
            let selectedLocations = outlineView.selectedExplorerLocations
            let clipView = outlineView.enclosingScrollView?.contentView
            let origin = clipView?.bounds.origin ?? .zero
            let topRow = outlineView.row(at: NSPoint(x: 0, y: origin.y + 1))
            let topLocation = (outlineView.item(atRow: topRow) as? ExplorerItem)?.location
            let topOffset = topRow >= 0 ? origin.y - outlineView.rect(ofRow: topRow).minY : 0

            _ = store.updateTree(gitChanges: gitChanges, remoteChanges: remoteChanges)
            guard renderedRevision != store.contentRevision || renderedExpansionRevision != store.expansionRevision else {
                selectActiveFile(in: outlineView)
                return
            }
            renderedRevision = store.contentRevision
            renderedExpansionRevision = store.expansionRevision
            renderedRootLocation = store.treeLocation
            isRestoring = true
            defer { isRestoring = false }
            outlineView.reloadData()
            if let root = store.treeLocation, let expanded = store.expandedLocations[root] {
                restoreExpansion(in: store.rootItems, locations: expanded, outlineView: outlineView)
            } else if rootChanged {
                expandChangedDirectories(in: store.rootItems, outlineView: outlineView)
                if let root = store.treeLocation {
                    store.expandedLocations[root] = Set(store.cachedItems.filter { outlineView.isItemExpanded($0) }.map(\.location))
                }
            }
            updateColumnWidth()
            if !rootChanged {
                var selection = IndexSet()
                var scrollOrigin = origin
                for row in 0..<outlineView.numberOfRows {
                    guard let item = outlineView.item(atRow: row) as? ExplorerItem else { continue }
                    if selectedLocations.contains(item.location) { selection.insert(row) }
                    if item.location == topLocation { scrollOrigin.y = outlineView.rect(ofRow: row).minY + topOffset }
                }
                outlineView.selectRowIndexes(selection, byExtendingSelection: false)
                if let clipView {
                    let bounds = NSRect(origin: scrollOrigin, size: clipView.bounds.size)
                    clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
                    outlineView.enclosingScrollView?.reflectScrolledClipView(clipView)
                }
            }
            selectActiveFile(in: outlineView)
        }

        private func selectActiveFile(in outlineView: NSOutlineView) {
            guard needsActiveSelection, let activeLocation else { return }
            for row in 0..<outlineView.numberOfRows {
                guard let item = outlineView.item(atRow: row) as? ExplorerItem,
                      item.location == activeLocation else { continue }
                let wasRestoring = isRestoring
                isRestoring = true
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                isRestoring = wasRestoring
                needsActiveSelection = false
                break
            }
        }

        private func updateColumnWidth() {
            guard let outlineView else { return }
            let cell = ExplorerItemView(identifier: .init("measurement"))
            var width: CGFloat = 0
            for row in 0..<outlineView.numberOfRows {
                guard let item = outlineView.item(atRow: row) as? ExplorerItem else { continue }
                let edit = nameEdit?.item === item ? nameEdit : nil
                cell.nameField?.stringValue = edit?.name ?? item.location.name
                cell.nameField?.isBezeled = edit != nil
                let indentation = outlineView.frameOfCell(atColumn: 0, row: row).minX
                width = max(width, indentation + cell.requiredWidth)
            }
            outlineView.fitExplorerColumn(to: width)
        }

        private func restoreExpansion(in items: [ExplorerItem], locations: Set<FileLocation>, outlineView: NSOutlineView) {
            for item in items where item.isDirectory {
                if locations.contains(item.location) {
                    store.expand(item)
                    outlineView.expandItem(item)
                    restoreExpansion(in: store.children(for: item), locations: locations, outlineView: outlineView)
                }
            }
        }

        private func expandChangedDirectories(in items: [ExplorerItem], outlineView: NSOutlineView) {
            for item in items where item.isDirectory && store.decorations[item.location] != nil {
                outlineView.expandItem(item)
                expandChangedDirectories(in: store.children(for: item), outlineView: outlineView)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            store.displayedChildren(for: item as? ExplorerItem).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            store.displayedChildren(for: item as? ExplorerItem)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let item = item as? ExplorerItem else { return false }
            return item.isDirectory && item !== nameEdit?.item && !store.isUnavailable(item)
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            guard let item = item as? ExplorerItem else { return false }
            return !store.isUnavailable(item)
        }

        func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
            guard let item = item as? ExplorerItem else { return false }
            return !store.isUnavailable(item)
        }

        func outlineViewItemWillExpand(_ notification: Notification) {
            guard !isRestoring, let item = notification.userInfo?["NSObject"] as? ExplorerItem else { return }
            if let root = store.treeLocation { store.expandedLocations[root, default: []].insert(item.location) }
            store.expand(item)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            updateDisclosure(notification)
            guard !isRestoring else { return }
            updateColumnWidth()
            if let outlineView { selectActiveFile(in: outlineView) }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            updateDisclosure(notification)
            guard !isRestoring, let root = store.treeLocation,
                  let item = notification.userInfo?["NSObject"] as? ExplorerItem else { return }
            store.expandedLocations[root]?.remove(item.location)
            updateColumnWidth()
        }

        private func updateDisclosure(_ notification: Notification) {
            guard let outlineView, let item = notification.userInfo?["NSObject"] as? ExplorerItem else { return }
            let row = outlineView.row(forItem: item)
            guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ExplorerItemView else { return }
            cell.updateDisclosure(expandable: self.outlineView(outlineView, isItemExpandable: item),
                                  expanded: outlineView.isItemExpanded(item))
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard
                !isRestoring, nameEdit == nil,
                let outlineView = notification.object as? NSOutlineView,
                let item = outlineView.item(atRow: outlineView.selectedRow) as? ExplorerItem,
                !item.isDirectory
            else {
                return
            }
            onOpenTemporaryTab(item.location)
        }

        @objc func openSelectedFile(_ sender: NSOutlineView) {
            guard nameEdit == nil, let item = sender.item(atRow: sender.clickedRow) as? ExplorerItem, !item.isDirectory else { return }
            onFileOpen(item.location)
        }

        func openSelection() {
            guard nameEdit == nil, let outlineView,
                  let item = outlineView.item(atRow: outlineView.selectedRow) as? ExplorerItem,
                  !store.isUnavailable(item) else { return }
            if item.isDirectory {
                if outlineView.isItemExpanded(item) { outlineView.collapseItem(item) }
                else { outlineView.expandItem(item) }
            } else { onFileOpen(item.location) }
        }

        func outlineView(
            _ outlineView: NSOutlineView,
            viewFor tableColumn: NSTableColumn?,
            item: Any
        ) -> NSView? {
            guard let item = item as? ExplorerItem else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("file")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: nil) as? ExplorerItemView)
                ?? ExplorerItemView(identifier: identifier)
            let edit = nameEdit?.item === item ? nameEdit : nil
            let location = item.location.localURL.map { FileLocation.local($0.standardizedFileURL) } ?? item.location
            cell.update(item: item, change: store.decorations[location],
                        unavailable: store.isUnavailable(item), editingName: edit?.name, editingOperation: edit?.operation)
            cell.updateDisclosure(expandable: self.outlineView(outlineView, isItemExpandable: item),
                                  expanded: outlineView.isItemExpanded(item))
            cell.nameField?.delegate = edit == nil ? nil : self
            return cell
        }

    }
}

private extension NSOutlineView {
    var selectedExplorerLocations: [FileLocation] {
        selectedRowIndexes.compactMap { (item(atRow: $0) as? ExplorerItem)?.location }
    }
}

final class FileOutlineControl: NSOutlineView {
    var dragStarted = false
    var basePath: String?
    weak var store: ExplorerStore?
    var onShowDiff: (FileLocation) -> Void = { _ in }
    var onAction: (ExplorerContextMenu.Action, FileLocation) -> Void = { _, _ in }
    var onDownload: (([FileLocation]) -> Void)?

    var onEdit: (ExplorerStore.NameEdit.Operation, ExplorerItem) -> Void = { _, _ in }
    var onOpenSelection: () -> Void = {}
    var onSelectContextRow: (Int) -> Void = { _ in }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        // Avoid retained AppKit disclosure cells without disabling native outline navigation.
        .zero
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        guard column == 0, row >= 0 else { return frame }
        let leading = 16 + CGFloat(level(forRow: row)) * indentationPerLevel
        frame.size.width = max(0, frame.maxX - leading)
        frame.origin.x = leading
        return frame
    }

    override func keyDown(with event: NSEvent) {
        if store?.nameEdit == nil,
           handleExplorerNavigation(event, canSelect: { row in
               guard let item = self.item(atRow: row) as? ExplorerItem else { return false }
               return self.store?.isUnavailable(item) != true
           }, open: onOpenSelection) { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard store?.nameEdit == nil else { return nil }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0, let root = store?.treeLocation {
            let item = ExplorerItem(location: root, isDirectory: true)
            return ExplorerContextMenu(location: root, isDirectory: true, basePath: basePath, createsOnly: true,
                                       onEdit: { [weak self] operation in self?.onEdit(operation, item) },
                                       onShowDiff: onShowDiff)
        }
        guard row >= 0, let item = item(atRow: row) as? ExplorerItem else { return nil }
        onSelectContextRow(row)
        let download = onDownload.map { action in
            let locations = selectedExplorerLocations
            return { action(locations) }
        }

        return ExplorerContextMenu(location: item.location, isDirectory: item.isDirectory,
                                   basePath: basePath, allowsActions: store?.isUnavailable(item) != true,
                                   onEdit: { [weak self] operation in self?.onEdit(operation, item) },
                                   onAction: onAction, onDownload: download, onShowDiff: onShowDiff)
    }

    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0, store?.nameEdit == nil {
            deselectAll(nil)
            return
        }
        if !event.modifierFlags.intersection([.shift, .command]).isEmpty {
            super.mouseDown(with: event)
            return
        }
        guard
            row >= 0,
            let item = item(atRow: row) as? ExplorerItem,
            item.isDirectory
        else {
            super.mouseDown(with: event)
            return
        }

        if (view(atColumn: 0, row: row, makeIfNecessary: false) as? ExplorerItemView)?.nameField?.isEditable == true {
            super.mouseDown(with: event)
            return
        }
        guard store?.isUnavailable(item) != true else { return }
        dragStarted = false
        super.mouseDown(with: event)
        guard !dragStarted else { return }
        if isItemExpanded(item) {
            collapseItem(item)
        } else {
            expandItem(item)
        }
    }
}

extension NSTableView {
    func fitExplorerColumn(to contentWidth: CGFloat) {
        guard let column = tableColumns.first else { return }
        column.maxWidth = .greatestFiniteMagnitude
        let requiredWidth = ceil(contentWidth)
        // Set width before restoring its minimum so AppKit also updates the row cells.
        column.minWidth = 0
        column.width = max(requiredWidth, enclosingScrollView?.contentSize.width ?? 0)
        column.minWidth = requiredWidth
        setFrameSize(NSSize(width: column.width, height: frame.height))
    }

    func handleExplorerNavigation(_ event: NSEvent, canSelect: (Int) -> Bool = { _ in true },
                                  open: () -> Void) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if event.keyCode == 36 || event.keyCode == 76 {
            open()
            return true
        }
        let key = event.charactersIgnoringModifiers?.lowercased()
        guard key == "j" || key == "k" else { return false }
        let offset = key == "j" ? 1 : -1
        var row = selectedRow >= 0 ? selectedRow + offset : (offset > 0 ? 0 : numberOfRows - 1)
        while row >= 0 && row < numberOfRows {
            if canSelect(row) {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                scrollRowToVisible(row)
                break
            }
            row += offset
        }
        return true
    }
}

struct RemoteFileTreeStatusView: View {
    let states: [String: RemoteTreeStore.State]

    var body: some View {
        ForEach(states.keys.sorted(), id: \.self) { path in
            switch states[path] {
            case let .failed(message):
                Text("\(path.isEmpty ? "ルート" : path)：\(message) — リロードで再取得")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            default: EmptyView()
            }
        }
    }
}

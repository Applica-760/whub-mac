import AppKit
import Foundation
import SwiftData
import Testing
import WhubCore
@testable import whub

@Suite(.serialized) @MainActor
struct ExplorerViewTests {
    @Test func disclosureTracksOpeningRestorationAndNameEditing() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        let folder = directory.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("file.txt"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        var opened = 0
        let coordinator = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in opened += 1 }, onFileOpen: { _ in opened += 1 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let outline = FileOutlineControl(frame: window.contentView!.bounds)
        outline.store = store
        outline.style = .sourceList
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        window.contentView?.addSubview(outline)
        coordinator.outlineView = outline
        coordinator.update(basePath: nil, gitChanges: [:])
        let parent = try #require(store.rootItems.first)
        func cell(_ item: ExplorerItem) throws -> ExplorerItemView {
            try #require(outline.view(atColumn: 0, row: outline.row(forItem: item), makeIfNecessary: true) as? ExplorerItemView)
        }
        func expectDisclosure(_ symbol: String) throws {
            let image = try #require(try cell(parent).disclosureImage.image)
            let expected = try #require(NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.tiffRepresentation)
            #expect(image.tiffRepresentation == expected)
        }
        #expect(outline.frameOfOutlineCell(atRow: 0) == .zero)
        try expectDisclosure("chevron.right")
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        coordinator.openSelection()
        #expect(outline.isItemExpanded(parent))
        try expectDisclosure("chevron.down")
        let child = try #require(store.children(for: parent).first)
        #expect(try cell(child).disclosureImage.image == nil)
        #expect(try !cell(parent).disclosureImage.isAccessibilityElement())
        #expect(opened == 0)
        #expect(outline.selectedRow == outline.row(forItem: parent))
        coordinator.openSelection()
        #expect(!outline.isItemExpanded(parent))
        try expectDisclosure("chevron.right")
        #expect(window.makeFirstResponder(outline))
        func sendArrow(_ character: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: code))
            outline.keyDown(with: event)
        }
        try sendArrow("\u{F703}", code: 124)
        #expect(outline.isItemExpanded(parent))
        try expectDisclosure("chevron.down")
        try sendArrow("\u{F702}", code: 123)
        #expect(!outline.isItemExpanded(parent))
        try expectDisclosure("chevron.right")
        outline.expandItem(parent)
        store.refresh()
        coordinator.update(basePath: nil, gitChanges: [:])
        #expect(outline.isItemExpanded(parent))
        try expectDisclosure("chevron.down")
        coordinator.beginEditing(.rename, item: parent)
        #expect(try cell(parent).disclosureImage.image == nil)
        coordinator.cancelEditing()
        coordinator.update(basePath: nil, gitChanges: [:])
        try expectDisclosure("chevron.down")
        for _ in 0..<20 {
            outline.reloadData()
            window.layoutIfNeeded()
        }
        func containsStandardDisclosure(_ view: NSView) -> Bool {
            if let button = view as? NSButton, let buttonCell = button.cell,
               String(describing: type(of: buttonCell)).contains("OutlineButtonCell") { return true }
            return view.subviews.contains(where: containsStandardDisclosure)
        }
        #expect(!containsStandardDisclosure(outline))
    }

    @Test func explorerSelectionKeepsRenderedFont() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("README.md"))
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        let coordinator = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        let outline = NSOutlineView(frame: window.contentView!.bounds)
        outline.style = .sourceList
        outline.backgroundColor = .black
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        window.contentView?.addSubview(outline)
        coordinator.outlineView = outline
        coordinator.update(basePath: nil, gitChanges: [:])
        let cell = try #require(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ExplorerItemView)
        let field = try #require(cell.nameField)
        window.layoutIfNeeded()
        #expect(field.bounds.width > 0 && field.bounds.height > 0)
        field.textColor = .white
        func renderedText() throws -> Data {
            let bitmap = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
            field.cacheDisplay(in: field.bounds, to: bitmap)
            var pixels: Set<String> = []
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    if let color = bitmap.colorAt(x: x, y: y) { pixels.insert(color.description) }
                }
            }
            #expect(pixels.count > 1)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let before = try #require(field.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let beforeImage = try renderedText()
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        window.layoutIfNeeded()
        field.textColor = .white
        let selected = try #require(field.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let selectedImage = try renderedText()
        #expect(selected == before)
        #expect(!NSFontManager.shared.traits(of: selected).contains(.boldFontMask))
        #expect(selectedImage == beforeImage)
    }
    @Test func tabMenuShowsOnlyFileActions() {
        let markdown = FileLocation.local(URL(fileURLWithPath: "/repo/readme.md"))
        var preview: FileLocation?
        var diff: FileLocation?
        let menu = ExplorerContextMenu(location: markdown, isDirectory: false, basePath: "/repo", tabMenu: true,
                                       onAction: { action, location in if case .showPreview = action { preview = location } },
                                       onShowDiff: { diff = $0 })
        #expect(menu.items.map { $0.isSeparatorItem ? "---" : $0.title } == ["Copy path", "Copy relative path", "---", "View Diffs", "Show Preview"])
        menu.performActionForItem(at: 0)
        #expect(NSPasteboard.general.string(forType: .string) == markdown.path)
        menu.performActionForItem(at: 3)
        menu.performActionForItem(at: 4)
        #expect(diff == markdown)
        #expect(preview == markdown)
        let visible = ExplorerContextMenu(location: markdown, isDirectory: false, basePath: "/repo", tabMenu: true,
                                          previewVisible: true,
                                          onAction: { action, location in if case .showPreview = action { preview = location } },
                                          onShowDiff: { _ in })
        #expect(visible.items.last?.title == "Hide Preview")
        preview = nil
        visible.performActionForItem(at: 4)
        #expect(preview == markdown)
        menu.performActionForItem(at: 1)
        #expect(NSPasteboard.general.string(forType: .string) == "readme.md")
        let html = ExplorerContextMenu(location: .local(URL(fileURLWithPath: "/repo/index.html")),
                                       isDirectory: false, basePath: nil, tabMenu: true, onShowDiff: { _ in })
        #expect(html.items.map { $0.isSeparatorItem ? "---" : $0.title } == ["Copy path", "Copy relative path", "---", "View Diffs"])
        #expect(!html.items[1].isEnabled)
    }
    @Test func contextSelectionDoesNotOpenTemporaryTabForClickedFile() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        let folder = directory.appendingPathComponent("folder")
        let file = folder.appendingPathComponent("file.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        var temporaryTabOpens = 0
        let coordinator = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in temporaryTabOpens += 1 }, onFileOpen: { _ in })
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        coordinator.update(basePath: nil, gitChanges: [:])
        let parent = try #require(store.rootItems.first)
        let cell = try #require(outline.view(atColumn: 0, row: outline.row(forItem: parent), makeIfNecessary: true) as? ExplorerItemView)
        let beforeFont = try #require(cell.nameField?.font)
        coordinator.selectContextRow(outline.row(forItem: parent), in: outline)
        #expect(outline.selectedRow == outline.row(forItem: parent))
        let selectedFont = try #require(cell.nameField?.font)
        #expect(selectedFont == beforeFont)
        #expect(!NSFontManager.shared.traits(of: selectedFont).contains(.boldFontMask))
        #expect(temporaryTabOpens == 0)
        outline.expandItem(parent)
        let child = try #require(store.children(for: parent).first)
        let row = outline.row(forItem: child)
        coordinator.update(basePath: nil, gitChanges: [:], activeTab: .file(.local(file)))
        #expect(outline.selectedRow == row)
        #expect(temporaryTabOpens == 0)
        coordinator.selectContextRow(outline.row(forItem: parent), in: outline)
        coordinator.update(basePath: nil, gitChanges: [:], activeTab: .file(.local(file)))
        #expect(outline.selectedRow == outline.row(forItem: parent))
        coordinator.update(basePath: nil, gitChanges: [:], activeTab: nil)
        #expect(temporaryTabOpens == 0)
    }
    @Test func explorerColumnScrollsWholeRowsAndShrinksWithContent() throws {
        final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            func numberOfRows(in tableView: NSTableView) -> Int { 2 }
            func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                let cell = ExplorerItemView(identifier: .init("file"))
                cell.nameField?.stringValue = String(repeating: "long-file-name", count: 20)
                return cell
            }
        }
        let rows = Rows()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        let table = NSTableView()
        table.dataSource = rows
        table.delegate = rows
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        scroll.hasHorizontalScroller = true
        scroll.documentView = table
        table.reloadData()
        let cell = ExplorerItemView(identifier: .init("file"))
        cell.nameField?.stringValue = String(repeating: "long-file-name", count: 20)
        table.fitExplorerColumn(to: cell.requiredWidth)
        scroll.layoutSubtreeIfNeeded()
        #expect(table.tableColumns[0].width >= cell.requiredWidth)
        #expect(table.bounds.width > scroll.contentSize.width)
        let rendered = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ExplorerItemView)
        rendered.layoutSubtreeIfNeeded()
        let name = try #require(rendered.nameField)
        #expect(name.frame.width >= name.intrinsicContentSize.width)
        scroll.contentView.scroll(to: NSPoint(x: 100, y: 0))
        #expect(scroll.contentView.bounds.origin.x == 100)
        table.fitExplorerColumn(to: 80)
        scroll.layoutSubtreeIfNeeded()
        #expect(table.frame.width >= scroll.contentSize.width)
        #expect(table.tableColumns[0].width < cell.requiredWidth)
        scroll.setFrameSize(NSSize(width: 480, height: 200))
        scroll.layoutSubtreeIfNeeded()
        #expect(table.frame.width >= scroll.contentSize.width)
    }

    @Test func markdownPreviewMenuTargetsAvailableMarkdownFiles() throws {
        let url = URL(fileURLWithPath: "/repo/notes.MD")
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        let remote = FileLocation.remote(hostID: host.persistentModelID, path: url.path)
        for location in [FileLocation.local(url), remote] {
            var received: (ExplorerContextMenu.Action, FileLocation)?
            let menu = ExplorerContextMenu(location: location, isDirectory: false, basePath: "/repo",
                onAction: { received = ($0, $1) }, onShowDiff: { _ in })
            let index = try #require(menu.items.firstIndex { $0.title == "Show Preview" })
            #expect(index == menu.items.count - 1)
            #expect(menu.items[index].isEnabled)
            menu.performActionForItem(at: index)
            #expect(received?.0 == .showPreview && received?.1 == location)
        }
        for (path, directory, allowed) in [("/repo/page.html", false, true), ("/repo/notes.md", true, true),
                                            ("/repo/notes.md", false, false)] {
            let other = ExplorerContextMenu(location: .local(URL(fileURLWithPath: path)), isDirectory: directory,
                                            basePath: "/repo", allowsActions: allowed, onShowDiff: { _ in })
            #expect(!other.items.contains { $0.title == "Show Preview" })
        }
    }

    @Test func explorerKeysMoveSelectionOpenAndLeaveTextEditingAlone() {
        final class Rows: NSObject, NSTableViewDataSource {
            func numberOfRows(in tableView: NSTableView) -> Int { 4 }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let table = NSTableView(frame: window.contentView!.bounds)
        let rows = Rows()
        table.addTableColumn(NSTableColumn(identifier: .init("file")))
        table.dataSource = rows
        window.contentView?.addSubview(table)
        table.reloadData()
        #expect(window.makeFirstResponder(table))
        var opened = 0
        func send(_ key: String, code: UInt16 = 0, modifiers: NSEvent.ModifierFlags = []) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else {
                Issue.record("Could not create a key-down event for \(key.debugDescription)")
                return false
            }
            return table.handleExplorerNavigation(event, canSelect: { $0 != 1 }, open: { opened += 1 })
        }
        #expect(send("j"))
        #expect(table.selectedRow == 0)
        #expect(send("j"))
        #expect(table.selectedRow == 2)
        #expect(send("k"))
        #expect(table.selectedRow == 0)
        #expect(send("k"))
        #expect(table.selectedRow == 0)
        #expect(send("\r", code: 36))
        #expect(opened == 1)
        #expect(window.firstResponder === table)
        #expect(!send("j", modifiers: .command))
        let input = NSTextView(frame: .zero)
        window.contentView?.addSubview(input)
        #expect(window.makeFirstResponder(input))
        #expect(!send("j"))
        #expect(!send("\r", code: 36))
        #expect(opened == 1)
    }

    @Test func explorerFocusReturnsToEditorBodyAndPreservesCursor() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 100, y: 0, width: 300, height: 300))
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        window.contentView?.addSubview(content)
        window.contentView?.addSubview(sidebar)
        let header = NSTextView(frame: NSRect(x: 0, y: 250, width: 300, height: 50))
        let editor = CodeTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 250))
        editor.string = "cursor position"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        content.addSubview(header)
        content.addSubview(editor)
        let table = NSTableView(frame: sidebar.bounds)
        table.addTableColumn(NSTableColumn(identifier: .init("file")))
        sidebar.addSubview(table)
        let focus = ExplorerFocusNavigation()
        focus.sidebar.view = sidebar
        focus.content.view = content
        focus.list = table
        #expect(window.makeFirstResponder(header))
        focus.toggle(prefersEditor: true)
        #expect(window.firstResponder === table)
        focus.toggle(prefersEditor: true)
        #expect(window.firstResponder === editor)
        focus.toggle(prefersEditor: true)
        focus.toggle(prefersEditor: true)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
    }

    @Test func contextMenuCopiesPathsAndOpensDiffsForClickedFiles() throws {
        let url = URL(fileURLWithPath: "/repo/src/file.swift")
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        let remote = FileLocation.remote(hostID: host.persistentModelID, path: url.path)
        for location in [FileLocation.local(url), remote] {
            var opened: FileLocation?
            let menu = ExplorerContextMenu(location: location, isDirectory: false, basePath: "/repo") { opened = $0 }
            let copyPath = try #require(menu.items.firstIndex { $0.title == "Copy path" })
            menu.performActionForItem(at: copyPath)
            #expect(NSPasteboard.general.string(forType: .string) == url.path)
            let copyRelativePath = try #require(menu.items.firstIndex { $0.title == "Copy relative path" })
            menu.performActionForItem(at: copyRelativePath)
            #expect(NSPasteboard.general.string(forType: .string) == "src/file.swift")
            let viewDiffs = try #require(menu.items.firstIndex { $0.title == "View Diffs" })
            #expect(menu.items[viewDiffs].isEnabled)
            menu.performActionForItem(at: viewDiffs)
            #expect(opened == location)

            let directory = ExplorerContextMenu(location: location.parent, isDirectory: true, basePath: nil) { _ in }
            let directoryDiffs = try #require(directory.item(withTitle: "View Diffs"))
            #expect(!directoryDiffs.isEnabled)
            let directoryRelativePath = try #require(directory.item(withTitle: "Copy relative path"))
            #expect(!directoryRelativePath.isEnabled)
        }
        let explorer = ExplorerStore()
        explorer.selectedLocation = .local(url.deletingLastPathComponent())
        explorer.showsDiff = true
        explorer.selectedLocation = remote
        #expect(explorer.showsDiff)
    }

    @Test func eachOutlineRendersSharedTreeUpdates() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("first.swift"))
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        let first = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let second = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let outlines = [NSOutlineView(), NSOutlineView()]
        for (coordinator, outline) in zip([first, second], outlines) {
            outline.addTableColumn(NSTableColumn(identifier: .init("name")))
            outline.dataSource = coordinator
            outline.delegate = coordinator
            coordinator.outlineView = outline
            coordinator.update(basePath: nil, gitChanges: [:])
            #expect(outline.numberOfRows == 1)
        }
        try Data().write(to: directory.appendingPathComponent("second.swift"))
        store.refresh()
        first.update(basePath: nil, gitChanges: [:])
        second.update(basePath: nil, gitChanges: [:])
        #expect(outlines.allSatisfy { $0.numberOfRows == 2 })
        // A recreated outline must render even when the shared data is already current.
        let recreated = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let outline = NSOutlineView()
        outline.addTableColumn(NSTableColumn(identifier: .init("name")))
        outline.dataSource = recreated
        outline.delegate = recreated
        recreated.outlineView = outline
        recreated.update(basePath: nil, gitChanges: [:])
        #expect(outline.numberOfRows == 2)
    }

    @Test func fileOperationsTargetClickedItemWhenAllowed() throws {
        let url = URL(fileURLWithPath: "/repo/page.HTML")
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        let remote = FileLocation.remote(hostID: host.persistentModelID, path: url.path)
        let locations: [(FileLocation, String?)] = [(.local(url), "/repo"), (remote, nil)]
        for (location, basePath) in locations {
            var received: (ExplorerContextMenu.Action, FileLocation)?
            var edited: ExplorerStore.NameEdit.Operation?
            let menu = ExplorerContextMenu(location: location, isDirectory: false, basePath: basePath,
                onEdit: { edited = $0 }, onAction: { received = ($0, $1) }, onShowDiff: { _ in })
            #expect(menu.items.map { $0.isSeparatorItem ? "---" : $0.title } == [
                "New File", "New Folder", "---", "Copy path", "Copy relative path", "---",
                "View Diffs", "Rename", "Move to Trash"
            ])
            let trashIndex = try #require(menu.items.firstIndex { $0.title == "Move to Trash" })
            #expect(menu.items[trashIndex].isEnabled)
            menu.performActionForItem(at: trashIndex)
            #expect(received?.0 == .trash && received?.1 == location)
            for (operation, title) in [(ExplorerStore.NameEdit.Operation.newFile, "New File"), (.newFolder, "New Folder"), (.rename, "Rename")] {
                let index = try #require(menu.items.firstIndex { $0.title == title })
                #expect(menu.items[index].isEnabled)
                menu.performActionForItem(at: index)
                #expect(edited == operation)
            }
            let blocked = ExplorerContextMenu(location: location.parent, isDirectory: true, basePath: nil,
                                              allowsActions: false, onShowDiff: { _ in })
            #expect(blocked.items.map { $0.isSeparatorItem ? "---" : $0.title } == [
                "Copy path", "Copy relative path", "---", "View Diffs"
            ])
        }
    }

    @Test func inlineNamesUseChildRowsAndPreserveFailedInput() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        let folder = directory.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("existing.txt"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        let coordinator = ExplorerOutlineView.Coordinator(store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        coordinator.update(basePath: nil, gitChanges: [:])
        let parent = try #require(store.rootItems.first)
        let root = ExplorerItem(location: .local(directory), isDirectory: true)
        let rootMenu = ExplorerContextMenu(location: root.location, isDirectory: true, basePath: nil,
                                           createsOnly: true, onEdit: { coordinator.beginEditing($0, item: root) },
                                           onShowDiff: { _ in })
        #expect(rootMenu.items.map(\.title) == ["New File", "New Folder"])
        rootMenu.performActionForItem(at: 0)
        let rootEdit = try #require(store.nameEdit)
        #expect(rootEdit.target == root.location)
        #expect(rootEdit.parent == nil)
        #expect(outline.row(forItem: rootEdit.item) >= 0)
        coordinator.cancelEditing()
        for action in [ExplorerStore.NameEdit.Operation.newFile, .newFolder] {
            coordinator.beginEditing(action, item: parent)
            let edit = try #require(store.nameEdit)
            #expect(edit.target.path == folder.path)
            #expect(edit.parent === parent)
            #expect(outline.isItemExpanded(parent))
            #expect(outline.parent(forItem: edit.item) as? ExplorerItem === parent)
            #expect(edit.item.isDirectory == (action == .newFolder))
            #expect(!FileManager.default.fileExists(atPath: edit.item.location.path))
            store.updateName("partial")
            coordinator.beginEditing(.rename, item: edit.item)
            #expect(store.nameEdit?.item === edit.item)
            #expect(store.nameEdit?.operation == action)
            #expect(store.nameEdit?.name == "partial")
            coordinator.onCommitName = { throw FileOperation.OperationError.invalidName }
            #expect(throws: FileOperation.OperationError.self) { try coordinator.commitName("../bad") }
            #expect(store.nameEdit?.name == "../bad")
            coordinator.cancelEditing()
            #expect(store.nameEdit == nil)
            #expect(outline.numberOfRows == 2)
        }
        let existing = try #require(store.children(for: parent).first)
        coordinator.beginEditing(.newFile, item: existing)
        #expect(store.nameEdit?.target.path == folder.path)
        coordinator.cancelEditing()
        coordinator.beginEditing(.rename, item: existing)
        #expect(store.nameEdit?.item === existing)
        #expect(store.nameEdit?.name == "existing.txt")
        var committed = false
        coordinator.onCommitName = {
            let edit = try #require(store.nameEdit)
            #expect(edit.operation == .rename)
            #expect(edit.target == .local(folder.appendingPathComponent("existing.txt")))
            #expect(edit.name == "renamed.txt")
            committed = true
            store.cancelNameEditing()
        }
        try coordinator.commitName("renamed.txt")
        #expect(committed)
        #expect(store.nameEdit == nil)
        store.beginNameEditing(.newFile, item: parent, parent: nil)
        coordinator.update(basePath: nil, gitChanges: [:])
        let externalEdit = try #require(store.nameEdit)
        #expect(outline.row(forItem: externalEdit.item) >= 0)
        store.cancelNameEditing()
        coordinator.update(basePath: nil, gitChanges: [:])
        #expect(outline.row(forItem: externalEdit.item) == -1)
        coordinator.beginEditing(.newFile, item: parent)
        store.selectedLocation = .local(folder)
        coordinator.update(basePath: nil, gitChanges: [:])
        #expect(store.nameEdit == nil)
    }
}

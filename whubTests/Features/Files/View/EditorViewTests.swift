import AppKit
import SwiftData
import SwiftUI
import Testing
import WhubCore
import WhubClient
@testable import WhubAgent
@testable import whub

// TAB-F-001：Cmd＋1〜9で、アクティブなペインの表示順に対応するタブを選択できる。
// - 対応テスト：tabShortcutsPreserveEditorStateAndCloseSelectedTabs、TerminalViewTests.numberKeysSwitchTerminalFocusAndRetainSessions、
//   AgentBookViewTests.numberShortcutsSwitchInputAndRetainAgentSessions
// TAB-F-007：複数タブでCmd＋Wを押すと選択中のタブだけが閉じ、残ったタブは状態を保って選択される。
// - 前提：FileEditorは保存済みのファイルを閉じ、AgentBookは確認ダイアログで承認する。
// - 対応テスト：tabShortcutsPreserveEditorStateAndCloseSelectedTabs、TerminalViewTests.commandWClosesSelectedTerminalTabAndFocusesReplacement、
//   AgentBookViewTests.commandWConfirmsCloseAndFocusesRemainingAgentTab
// TAB-F-008：FileEditorで最後の保存済みタブをCmd＋Wで閉じると、タブが0枚になる。
// - 対応テスト：tabShortcutsPreserveEditorStateAndCloseSelectedTabs、EditorStoreTests.localEditingAndTabs
@Suite @MainActor
struct EditorViewTests {
    @Test func workspaceEditorFollowsFileSelectionAfterProjectSwitch() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FilesStore()
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        let database = try testModelContainer()
        let book = AgentBookStore(context: database.mainContext,
                                 runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }), notify: { _ in })
        defer { book.disconnect() }
        let firstURL = directory.appendingPathComponent("first.txt")
        let secondURL = directory.appendingPathComponent("second.txt")
        try Data("first file".utf8).write(to: firstURL)
        try Data("second file".utf8).write(to: secondURL)
        files.openTemporaryTab(.local(firstURL), hosts: [], connections: connections, servers: servers)
        try await waitUntil { files.activeEditor.local.fileStores.values.allSatisfy { !$0.isLoading } }
        let first = try #require(files.activeEditor.file(for: .local(firstURL)))
        let leftFocus = TabPaneFocus()
        let contentFocus = TabPaneFocus()
        let host = NSHostingView(rootView: WorkspaceEditorTestRoot(files: files, leftFocus: leftFocus, contentFocus: contentFocus)
            .environmentObject(book).environmentObject(connections).environmentObject(servers)
            .modelContainer(database))
        let window = TestKeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close(); withExtendedLifetime(database) {} }
        window.contentView = host
        try? await waitUntil {
            host.layoutSubtreeIfNeeded()
            return !first.editorViews.views.isEmpty
        }
        try #require(!first.editorViews.views.isEmpty, "Initial file editor is displayed")
        files.explorer.selectedLocation = .local(directory)
        files.openTemporaryTab(.local(secondURL), hosts: [], connections: connections, servers: servers)
        try await waitUntil { files.activeEditor.local.fileStores.values.allSatisfy { !$0.isLoading } }
        #expect(files.activeEditor.selectedTab == .local(secondURL))
        let second = try #require(files.activeEditor.file(for: .local(secondURL)))
        try? await waitUntil {
            host.layoutSubtreeIfNeeded()
            return second.editorViews.views.values.contains { $0.documentView is CodeTextView }
        }
        #expect(!second.editorViews.views.isEmpty, "File editor follows project selection")
        let text = try #require(second.editorViews.views.values.first?.documentView as? CodeTextView)
        let content = try #require(contentFocus.view)
        #expect(text.isDescendant(of: content))
        leftFocus.activate()
        #expect(window.firstResponder === leftFocus.view)
        #expect(window.makeFirstResponder(text))
        #expect(leftFocus.contains(window))
        #expect(contentFocus.contains(window))
        withExtendedLifetime(host) {}
    }

    @Test func tabShortcutsPreserveEditorStateAndCloseSelectedTabs() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTabTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FilesStore()
        let store = files.activeEditor
        let locations = try (1...9).map { index in
            let url = directory.appendingPathComponent("file\(index).md")
            try Data("# File \(index)".utf8).write(to: url)
            let location = FileLocation.local(url)
            store.local.load(location)
            store.open(location)
            return location
        }
        try await waitUntil { store.local.fileStores.values.allSatisfy { !$0.isLoading } }
        let documents = try locations.map { try #require(store.file(for: $0)) }
        let host = NSHostingView(rootView: EditorView().environmentObject(store)
            .environmentObject(files).environmentObject(files.git))
        let window = TestKeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder is CodeTextView
        }
        var editors: [CodeTextView] = []

        for (index, keyCode) in [18, 19, 20, 21, 23, 22, 26, 28, 25].enumerated() {
            try sendCommandKey(String(index + 1), code: UInt16(keyCode), to: window)
            // TAB-F-002：切替先の本文にフォーカスが移り、保持したカーソル位置から編集できる。
            try await waitUntil {
                host.layoutSubtreeIfNeeded()
                return store.selectedTab == locations[index]
                    && documents[index].editorViews.views.values.contains { $0.documentView === window.firstResponder }
            }
            let editor = try #require(window.firstResponder as? CodeTextView)
            editors.append(editor)
            #expect(store.file(for: locations[index]) === documents[index])
            if index == 0 {
                editor.setSelectedRange(NSRange(location: 3, length: 0))
                editor.insertText("X", replacementRange: editor.selectedRange())
            }
        }
        try sendCommandKey("1", code: 18, to: window)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder === editors[0]
        }
        #expect(editors[0].string == "# FXile 1")
        #expect(editors[0].selectedRange() == NSRange(location: 4, length: 0))
        #expect(documents[0].hasUnsavedChanges)
        editors[0].insertText("Y", replacementRange: editors[0].selectedRange())
        #expect(editors[0].string == "# FXYile 1")
        try sendCommandKey("9", code: 25, to: window)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder === editors[8]
        }
        try sendCommandKey("w", code: 13, to: window)
        #expect(store.tabs.count == 8)
        #expect(store.tabs.contains(try #require(store.selectedTab)))
        #expect(store.file(for: locations[8]) == nil)
        #expect(store.file(for: locations[0]) === documents[0])
        #expect(documents[0].textStorage.string == "# FXYile 1")
        for location in locations.dropFirst().dropLast() { store.close(location) }
        try await #require(store.local.fileStores[locations[0]]).save()
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder === editors[0]
        }
        try sendCommandKey("w", code: 13, to: window)
        #expect(store.tabs.isEmpty && store.selectedTab == nil)
    }

    @Test func fileEditorRestoresFocusAndPositionAfterFeatureSwitch() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("focus.txt")
        try Data((0..<100).map { "line \($0) 日本語😀\n" }.joined().utf8).write(to: url)
        let files = FilesStore()
        let store = files.activeEditor
        let location = FileLocation.local(url)
        store.local.load(location)
        try await waitUntil { store.local.fileStores[location]?.isLoading == false }
        store.open(location)
        let file = try #require(store.file(for: location))
        let window = EditorFocusTestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 450),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let container = try #require(window.contentView)
        let coordinator = RetainedPageContainer<Int, AnyView>.Coordinator()
        let otherFile = EditContentStore(source: "AgentBook substitute")
        var selectedPage = 1
        let root: (Int, RetainedPageActivity) -> AnyView = { page, activity in
            let content = page == 1
                ? AnyView(EditorView().environmentObject(store).environmentObject(files).environmentObject(files.git))
                : AnyView(TextView(state: otherFile, editorID: "other", onEdit: {},
                                         source: otherFile.textStorage.string, language: nil, hunks: []))
            return AnyView(content.environment(\.isRetainedPageActive, page == selectedPage)
                .environment(\.retainedPageActivity, activity))
        }
        coordinator.update(container, selection: 1, availablePages: [1, 2], isActive: true, rootView: root)
        try await waitUntil {
            container.layoutSubtreeIfNeeded()
            return !file.editorViews.views.isEmpty
        }
        let editorID = try #require(file.editorViews.views.keys.first)
        let scroll = try #require(file.editorViews.views[editorID])
        let text = try #require(scroll.documentView as? CodeTextView)
        #expect(window.makeFirstResponder(text))
        text.insertText("edited ", replacementRange: NSRange(location: 0, length: 0))
        let selection = (text.string as NSString).range(of: "line 25")
        text.setSelectedRange(selection)
        text.scrollRangeToVisible(selection)
        let origin = scroll.contentView.bounds.origin
        #expect(file.hasUnsavedChanges)

        selectedPage = 2
        coordinator.update(container, selection: 2, availablePages: [1, 2], isActive: true, rootView: root)
        #expect(window.firstResponder !== text)
        container.layoutSubtreeIfNeeded()
        let otherText = try #require(otherFile.editorViews.views["other"]?.documentView)
        #expect(window.makeFirstResponder(otherText))
        #expect(file.editorViews.positions[editorID]?.selectedRanges == [selection])
        #expect(file.editorViews.positions[editorID]?.scrollOrigin == origin)
        // Simulate AppKit losing native selection while the editor is hidden.
        text.setSelectedRange(NSRange(location: 0, length: 0))
        selectedPage = 1
        coordinator.update(container, selection: 1, availablePages: [1, 2], isActive: true, rootView: root)
        try await waitUntil { window.firstResponder === text }
        #expect(text.selectedRange() == selection)
        let restoredOrigin = scroll.contentView.bounds.origin
        #expect(abs(restoredOrigin.x - origin.x) < 1)
        #expect(abs(restoredOrigin.y - origin.y) < 1)
        #expect(text.string.hasPrefix("edited "))

        selectedPage = 2
        coordinator.update(container, selection: 2, availablePages: [1, 2], isActive: true, rootView: root)
        selectedPage = 1
        coordinator.update(container, selection: 1, availablePages: [1, 2], isActive: true, rootView: root)
        selectedPage = 2
        coordinator.update(container, selection: 2, availablePages: [1, 2], isActive: true, rootView: root)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.firstResponder !== text)
    }

    @Test func fileEditorFocusFollowsProjectSwitchAndPreservesPosition() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FilesStore()
        let locations = ["one.txt", "two.txt"].map { FileLocation.local(directory.appendingPathComponent($0)) }
        var stores: [EditorStore] = []
        for location in locations {
            try Data((0..<100).map { "line \($0) 日本語😀\n" }.joined().utf8).write(to: #require(location.localURL))
            files.explorer.selectedLocation = location
            files.activeEditor.local.load(location)
            try await waitUntil { files.activeEditor.local.fileStores[location]?.isLoading == false }
            files.activeEditor.open(location)
            stores.append(files.activeEditor)
        }
        let window = EditorFocusTestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 450),
                                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let activity = RetainedPageActivity()
        activity.setActive(true)
        func root() -> AnyView {
            AnyView(EditorView().environmentObject(files.activeEditor).environmentObject(files)
                .environmentObject(files.git).environment(\.retainedPageActivity, activity))
        }
        files.explorer.selectedLocation = locations[0]
        let host = NSHostingView(rootView: root())
        window.contentView = host
        let firstFile = try #require(stores[0].file(for: locations[0]))
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return firstFile.editorViews.views.values.first?.documentView === window.firstResponder
                && window.firstResponder is CodeTextView
        }
        let scroll = try #require(firstFile.editorViews.views.values.first)
        let first = try #require(scroll.documentView as? CodeTextView)
        let remembered = (first.string as NSString).range(of: "line 10")
        first.setSelectedRange(remembered)
        first.savePosition()
        let selection = (first.string as NSString).range(of: "line 20")
        first.setSelectedRange(selection)
        first.scrollRangeToVisible(selection)
        let origin = scroll.contentView.bounds.origin

        files.explorer.selectedLocation = locations[1]
        let editorID = try #require(first.editorID)
        #expect(firstFile.editorViews.positions[editorID]?.selectedRanges == [selection])
        #expect(firstFile.editorViews.positions[editorID]?.scrollOrigin == origin)
        host.rootView = root()
        let secondFile = try #require(stores[1].file(for: locations[1]))
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return secondFile.editorViews.views.values.first?.documentView === window.firstResponder
                && window.firstResponder is CodeTextView
        }
        first.setSelectedRange(NSRange(location: 0, length: 0))
        files.explorer.selectedLocation = locations[0]
        host.rootView = root()
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder === first
        }
        #expect(first.selectedRange() == selection)
        #expect(abs(scroll.contentView.bounds.origin.y - origin.y) < 1)
        #expect(stores[0].selectedTab == locations[0])

        files.explorer.selectedLocation = locations[1]
        host.rootView = root()
        host.layoutSubtreeIfNeeded()
        files.explorer.selectedLocation = locations[0]
        host.rootView = root()
        activity.setActive(false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.firstResponder !== secondFile.editorViews.views.values.first?.documentView)
        let container = NSView(frame: host.frame)
        window.contentView = container
        host.frame.size.width = 700
        container.addSubview(host)
        let otherPane = NSTextView(frame: NSRect(x: 710, y: 0, width: 180, height: 200))
        container.addSubview(otherPane)
        host.layoutSubtreeIfNeeded()
        #expect(window.makeFirstResponder(otherPane))
        activity.setActive(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.firstResponder === otherPane)
    }

    @Test func editorPositionsAreSeparateAndClampAfterShorterContent() async throws {
        let first = EditContentStore(content: .text("日本語😀 first file"), isEditable: true)
        let second = EditContentStore(content: .text("second file"), isEditable: true)
        let firstHost = NSHostingView(rootView: TextView(state: first, editorID: "one", onEdit: {},
                                                             source: first.textStorage.string, language: nil, hunks: []))
        let secondHost = NSHostingView(rootView: TextView(state: first, editorID: "two", onEdit: {},
                                                              source: first.textStorage.string, language: nil, hunks: []))
        let otherHost = NSHostingView(rootView: TextView(state: second, editorID: "one", onEdit: {},
                                                             source: second.textStorage.string, language: nil, hunks: []))
        let window = EditorFocusTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1800, height: 300),
                                          styleMask: [.titled], backing: .buffered, defer: false)
        for (index, host) in [firstHost, secondHost, otherHost].enumerated() {
            host.frame = NSRect(x: index * 600, y: 0, width: 600, height: 300)
            window.contentView?.addSubview(host)
        }
        try await waitUntil {
            [firstHost, secondHost, otherHost].forEach { $0.layoutSubtreeIfNeeded() }
            return first.editorViews.views.count == 2 && second.editorViews.views.count == 1
        }
        let one = try #require(first.editorViews.views["one"]?.documentView as? CodeTextView)
        let two = try #require(first.editorViews.views["two"]?.documentView as? CodeTextView)
        let other = try #require(second.editorViews.views["one"]?.documentView as? CodeTextView)
        #expect(window.makeFirstResponder(one))
        one.setSelectedRange(NSRange(location: 6, length: 4))
        #expect(window.makeFirstResponder(two))
        two.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(window.makeFirstResponder(other))
        other.setSelectedRange(NSRange(location: 1, length: 2))
        other.savePosition()
        #expect(first.editorViews.positions["one"]?.selectedRanges == [NSRange(location: 6, length: 4)])
        #expect(first.editorViews.positions["two"]?.selectedRanges == [NSRange(location: 3, length: 0)])
        #expect(second.editorViews.positions["one"]?.selectedRanges == [NSRange(location: 1, length: 2)])
        first.replace(source: "x")
        one.restorePosition()
        two.restorePosition()
        other.restorePosition()
        #expect(one.selectedRange() == NSRange(location: 1, length: 0))
        #expect(two.selectedRange() == NSRange(location: 1, length: 0))
        #expect(other.selectedRange() == NSRange(location: 1, length: 2))
        withExtendedLifetime([firstHost, secondHost, otherHost]) {}
    }

    @Test func findBarPreservesUnsavedText() async throws {
        let file = EditContentStore(content: .text("saved"), isEditable: true)
        let source = "日本語 target 😀 target unsaved"
        file.textStorage.replaceCharacters(in: NSRange(location: 0, length: file.textStorage.length), with: source)
        file.content = .text(source)
        let host = NSHostingView(rootView: TextView(state: file, editorID: "find", onEdit: {},
                                                         source: source, language: nil, hunks: []))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return file.editorViews.views["find"] != nil
        }
        let scroll = try #require(file.editorViews.views["find"])
        let text = try #require(scroll.documentView as? CodeTextView)
        #expect(text.usesFindBar && text.isIncrementalSearchingEnabled)
        let action = NSMenuItem()
        action.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performTextFinderAction(action)
        #expect(scroll.isFindBarVisible)
        action.tag = NSTextFinder.Action.hideFindInterface.rawValue
        text.performTextFinderAction(action)
        #expect(!scroll.isFindBarVisible)
        #expect(text.string == source)
        #expect(file.hasUnsavedChanges)
        #expect(file.savedSource == "saved")
        #expect(!file.undoManager.canUndo)
        withExtendedLifetime(host) {}
    }

    @Test func editorClipsTextOutsideRulerAfterScrollingAndResizing() async throws {
        let line = String(repeating: "content ", count: 30) + "\n"
        let file = EditContentStore(source: String(repeating: line, count: 100))
        let host = NSHostingView(rootView: TextView(state: file, editorID: "clip", onEdit: {},
                                                         source: file.textStorage.string, language: nil, hunks: []))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return file.editorViews.views["clip"] != nil
        }
        let scroll = try #require(file.editorViews.views["clip"])
        let ruler = try #require(scroll.verticalRulerView)
        func checkRegions() {
            let rulerFrame = scroll.convert(ruler.bounds, from: ruler)
            #expect(scroll.contentView.frame.minX >= rulerFrame.maxX)
            #expect(scroll.contentView.clipsToBounds)
            #expect(scroll.contentView.contentInsets.left == 0)
        }
        checkRegions()
        #expect(scroll.contentView.bounds.minX == 0)
        scroll.contentView.scroll(to: NSPoint(x: 100, y: 100))
        scroll.tile()
        checkRegions()
        #expect(scroll.contentView.bounds.minX == 100)
        host.frame.size.width = 800
        host.layoutSubtreeIfNeeded()
        checkRegions()
        #expect(scroll.contentView.bounds.minX == 100)
        let oldThickness = ruler.ruleThickness
        file.updateReadOnly(source: String(repeating: line, count: 1000))
        host.rootView = TextView(state: file, editorID: "clip", onEdit: {},
                                      source: file.textStorage.string, language: nil, hunks: [])
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return ruler.ruleThickness > oldThickness
        }
        checkRegions()
        withExtendedLifetime(host) {}
    }

    @Test func localSaveCommandPreservesEncodingAndWatcherUpdatesDocument() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("file.txt")
        let bom = Data([0xef, 0xbb, 0xbf])
        try (bom + Data("first\r\n".utf8)).write(to: url)
        let files = FilesStore()
        let editor = files.activeEditor
        let connections = RemoteConnectionStore()
        let location = FileLocation.local(url)
        files.open(location, hosts: [], connections: connections, servers: RemoteServerStore(connections: connections))
        try await waitUntil { files.activeEditor.local.fileStores.values.allSatisfy { !$0.isLoading } }
        let local = try #require(editor.local.fileStores[location])
        let document = local.document
        #expect(editor.file(for: location) === document)
        document.content = .text("second\n")
        let text = CodeTextView()
        text.fileStore = document
        #expect(text.validateMenuItem(NSMenuItem(title: "Save", action: #selector(CodeTextView.saveDocument(_:)), keyEquivalent: "s")))
        text.saveDocument(nil)
        try await waitUntil { !document.hasUnsavedChanges && !local.isSaving }
        #expect(try Data(contentsOf: url) == bom + Data("second\r\n".utf8))
        #expect(!document.hasUnsavedChanges)
        try Data("updated externally".utf8).write(to: url)
        try await waitUntil { document.textStorage.string == "updated externally" }
        #expect(local.diskMessage == nil)
        editor.close(location)
        #expect(editor.local.fileStores.isEmpty)
        #expect(editor.file(for: location) == nil)
    }
}

// Keep focus tests independent of the user's foreground application.
@MainActor private final class EditorFocusTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private struct WorkspaceEditorTestRoot: View {
    @ObservedObject var files: FilesStore
    let leftFocus: TabPaneFocus
    let contentFocus: TabPaneFocus

    var body: some View {
        RetainedPageContainer(selection: FeaturePage.editor, focus: contentFocus) { page in
            page.content().environmentObject(files.activeEditor)
        }
        .background(TabPaneFocusView(focus: leftFocus, activatesOnClick: false))
        .environmentObject(files)
        .environmentObject(files.git)
    }
}

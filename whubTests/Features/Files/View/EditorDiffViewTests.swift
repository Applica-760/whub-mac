import AppKit
import Foundation
import SwiftUI
import Testing
import WhubCore
import WhubGit
@testable import whub

@Suite @MainActor
struct EditorDiffViewTests {
    // DIFF-F-011：EditorViewでCmd+Dを実行すると、タブを増やさず本文表示が通常ビューと差分ビューで切り替わり、通常表示へ戻したときにカーソル位置・スクロール位置・入力フォーカスを復元する。
    // 実機確認：DIFF-F-011（アプリ全体のメニューバー接続からのCmd+D操作）
    @Test func editorViewDiffToggleSwitchesViewAndRestoresPositionAndFocus() async throws {
        let fixture = try await GitTestFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try Data((0..<100).map { "line \($0) 日本語\n" }.joined().utf8).write(to: fixture.firstFile)
        let location = FileLocation.local(fixture.firstFile)
        let files = FilesStore()
        let editor = files.activeEditor
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        files.open(location, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[location]?.isLoading == false }
        let file = try #require(editor.file(for: location))

        let window = DiffTestKeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 450),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView: EditorView()
            .environmentObject(editor).environmentObject(files).environmentObject(files.git)
            .environmentObject(connections).environmentObject(servers)
            .environment(\.isRetainedPageActive, true))
        window.contentView = host
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return !file.editorViews.views.isEmpty
        }
        let scroll = try #require(file.editorViews.views.values.first)
        let text = try #require(scroll.documentView as? CodeTextView)
        #expect(window.makeFirstResponder(text))
        let selection = (text.string as NSString).range(of: "line 30")
        text.setSelectedRange(selection)
        text.scrollRangeToVisible(selection)
        let origin = scroll.contentView.bounds.origin

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            let editors = codeTextViews(in: host)
            return editors.count == 2 && editors.allSatisfy { !$0.isEditable }
        }
        // DIFF-F-011 基準：タブを増やさず本文が読み取り専用の差分2ペインへ切り替わる。
        #expect(editor.tabs == [location] && editor.isShowingDiff(location))

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder === text
        }
        // DIFF-F-011 基準：通常表示へ戻るとタブ数を保ったままフォーカス・カーソル位置・スクロール位置を復元する。
        #expect(editor.tabs == [location] && !editor.isShowingDiff(location))
        #expect(text.selectedRange() == selection)
        #expect(abs(scroll.contentView.bounds.origin.y - origin.y) < 1)

        editor.close(location)
    }

    // DIFF-F-012：タブの右クリックメニューは、通常表示中なら「View Diffs」、差分表示中なら「Hide Diffs」を表示し、実行で同一タブの通常表示と差分表示を切り替える。
    // 未検証：右クリックポップアップ経由のメニュー表示
    @Test func tabContextMenuTogglesViewAndHideDiffs() async throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorDiffViewTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sample.swift")
        try Data("let x = 1\n".utf8).write(to: url)
        let location = FileLocation.local(url)
        let files = FilesStore()
        let editor = files.activeEditor
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        files.open(location, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[location]?.isLoading == false }

        func makeMenu(tabMenu: Bool) -> ExplorerContextMenu {
            ExplorerContextMenu(
                location: location, isDirectory: false, basePath: directory.path,
                tabMenu: tabMenu, diffVisible: editor.isShowingDiff(location),
                onShowDiff: { files.toggleDiff($0, hosts: [], connections: connections, servers: servers) }
            )
        }

        let normalMenu = makeMenu(tabMenu: true)
        // DIFF-F-012 基準：通常表示中のタブメニューでは「View Diffs」を表示し、実行で同一タブが差分表示になる。
        let viewIndex = try #require(normalMenu.items.firstIndex { $0.title == "View Diffs" })
        #expect(normalMenu.item(withTitle: "Hide Diffs") == nil)
        normalMenu.performActionForItem(at: viewIndex)
        #expect(editor.tabs == [location] && editor.isShowingDiff(location))

        let diffMenu = makeMenu(tabMenu: true)
        // DIFF-F-012 基準：差分表示中のタブメニューでは「Hide Diffs」を表示し、実行で同一タブが通常表示へ戻る。
        let hideIndex = try #require(diffMenu.items.firstIndex { $0.title == "Hide Diffs" })
        #expect(diffMenu.item(withTitle: "View Diffs") == nil)
        let explorerMenu = makeMenu(tabMenu: false)
        #expect(explorerMenu.item(withTitle: "View Diffs") != nil && explorerMenu.item(withTitle: "Hide Diffs") == nil)
        diffMenu.performActionForItem(at: hideIndex)
        #expect(editor.tabs == [location] && !editor.isShowingDiff(location))

        editor.close(location)
    }

    // DIFF-F-013：Diff Explorerの選択行は選択中タブが差分表示中のときのみ該当ファイルと同期し、通常Explorerツリーの選択は表示モードにかかわらず選択中タブのファイルと同期する。
    @Test func explorersSyncSelectionWithActiveTabAndDiffMode() async throws {
        let fixture = try await GitTestFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let location = FileLocation.local(fixture.firstFile)
        let files = FilesStore()
        files.explorer.selectedLocation = .local(fixture.first)
        files.explorer.localTree.setRoot(fixture.first)
        files.git.setDiffEnabled(true)
        try await waitForGitTest { files.git.diffChanges[fixture.firstFile] == .added }
        let editor = files.activeEditor
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        files.open(location, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[location]?.isLoading == false }

        let diffHost = NSHostingView(rootView: ExplorerDiffView(
            git: files.git, editor: editor, focus: ExplorerFocusNavigation(),
            onOpenTemporaryTab: { _ in }, onOpen: { _ in }, onShowMarkdownPreview: { _ in }
        ))
        diffHost.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        try await waitForEditorTest {
            diffHost.layoutSubtreeIfNeeded()
            return tableView(in: diffHost)?.numberOfRows == 1
        }
        let diffTable = try #require(tableView(in: diffHost))

        let treeCoordinator = ExplorerOutlineView.Coordinator(
            store: files.explorer, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in }
        )
        let outline = makeOutline(coordinator: treeCoordinator)
        treeCoordinator.update(basePath: fixture.first.path, gitChanges: files.git.changes, activeTab: editor.selectedTab)

        // DIFF-F-013 基準：通常表示中はDiff Explorer未選択、通常ツリーは選択中タブのファイルを選択する。
        #expect(diffTable.selectedRow == -1)
        #expect(outline.selectedRow == 0)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest {
            diffHost.layoutSubtreeIfNeeded()
            return diffTable.selectedRow == 0
        }
        treeCoordinator.update(basePath: fixture.first.path, gitChanges: files.git.changes, activeTab: editor.selectedTab)
        // DIFF-F-013 基準：差分表示中はDiff Explorer・通常ツリーともに該当ファイルを選択する。
        #expect(diffTable.selectedRow == 0)
        #expect(outline.selectedRow == 0)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest {
            diffHost.layoutSubtreeIfNeeded()
            return diffTable.selectedRow == -1
        }
        // DIFF-F-013 基準：通常表示へ戻すとDiff Explorerの選択は解除される。
        #expect(diffTable.selectedRow == -1)

        editor.close(location)
        files.explorer.localTree.reset()
        files.git.stop()
    }

    private func makeOutline(coordinator: ExplorerOutlineView.Coordinator) -> NSOutlineView {
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        return outline
    }

    private func codeTextViews(in view: NSView) -> [CodeTextView] {
        let current = (view as? CodeTextView).map { [$0] } ?? []
        return current + view.subviews.flatMap { codeTextViews(in: $0) }
    }

    private func tableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let found = tableView(in: child) { return found }
        }
        return nil
    }
}

@MainActor private final class DiffTestKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

import AppKit
import Testing
import WhubCore
@testable import whub

@Suite @MainActor
struct AgentBookFileLinkViewTests {
    @Test func revealsNestedFileInDestinationTree() async throws {
        try await AgentBookFileLinkFixture.withProjects { fixture in
            let files = fixture.files
            let source = fixture.source
            let destination = fixture.destination
            let file = fixture.file
            let explorer = files.explorer
            let (outline, coordinator) = makeExplorerOutline(store: explorer)
            let folder = destination.appendingPathComponent("src", isDirectory: true)
            explorer.selectedLocation = .local(destination)
            explorer.localTree.setRoot(destination)
            coordinator.update(basePath: nil, gitChanges: [:])
            let parent = try #require(outline.item(atRow: 0) as? ExplorerItem)
            try #require(parent.location == .local(folder))
            try #require(!outline.isItemExpanded(parent))

            explorer.selectedLocation = .local(source)
            explorer.localTree.setRoot(source)
            coordinator.update(basePath: nil, gitChanges: [:])
            let sourceEditor = files.activeEditor
            // ABL-F-006：セッションの作業ディレクトリから相対リンクを解決する。
            try await fixture.clickLink(try #require(URL(string: "src/main.swift")))
            // ABL-F-001：リンク先が属するProjectにExplorerが切り替わる。
            #expect(explorer.selectedLocation == .local(destination))
            // ABL-F-002：移動先のEditorだけで通常タブが選択される。
            #expect(files.activeEditor !== sourceEditor)
            #expect(files.activeEditor.tabs == [.local(file)])
            #expect(files.activeEditor.selectedTab == .local(file))
            #expect(files.activeEditor.temporaryTab == nil)
            #expect(sourceEditor.tabs.isEmpty)
            let editor = files.activeEditor
            defer { editor.close(.local(file)) }
            explorer.localTree.setRoot(destination)
            coordinator.update(basePath: nil, gitChanges: [:], activeTab: editor.selectedTab)

            // ABL-F-009：移動先の閉じていた親フォルダが展開され、リンク先の行が選択される。
            let visibleParent = try #require(outline.item(atRow: 0) as? ExplorerItem)
            #expect(outline.isItemExpanded(visibleParent))
            let selectedItems = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ExplorerItem }
            #expect(selectedItems.map(\.location) == [.local(file)])
        }
    }

    @Test(arguments: ["projects/hidden", "../outside"])
    func opensFileWithoutSelectingATreeRow(folder: String) async throws {
        try await AgentBookFileLinkFixture.withProjects(prepare: { _, store, host in
            _ = try store.add(name: "hidden", gitURL: nil, host: host, isVisibleInExplorer: false)
        }) { fixture in
            let files = fixture.files
            let source = fixture.source
            let base = source.deletingLastPathComponent().deletingLastPathComponent()
            let file = folder == "../outside"
                ? base.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".swift")
                : base.appendingPathComponent(folder).appendingPathComponent("a.swift")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("let value = 5".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let explorer = files.explorer
            let (outline, coordinator) = makeExplorerOutline(store: explorer)
            coordinator.update(basePath: base.path, gitChanges: [:])
            fixture.openLink(file)
            try #require(explorer.selectedLocation == .local(base))
            let editor = files.activeEditor
            defer { editor.close(.local(file)) }
            explorer.localTree.setRoot(base)
            coordinator.update(basePath: base.path, gitChanges: [:], activeTab: editor.selectedTab)

            // ABL-F-010：BasePathのツリーに行がないリンク先でもタブを開き、ツリー上の行は選択しない。
            #expect(editor.selectedTab == .local(file))
            #expect(outline.selectedRowIndexes.isEmpty)
        }
    }

    private func makeExplorerOutline(store: ExplorerStore) -> (NSOutlineView, ExplorerOutlineView.Coordinator) {
        let coordinator = ExplorerOutlineView.Coordinator(
            store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in }
        )
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        return (outline, coordinator)
    }
}

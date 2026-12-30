import AppKit
import Testing
@testable import whub

@Suite @MainActor
struct ExplorerSelectionTests {
    // DL-F-004：複数選択した行のどれを右クリックしても選択を維持する。
    @Test(arguments: [0, 1])
    func rightClickInsideSelectionPreservesAllRows(_ row: Int) throws {
        let selection = try selectionAfterRightClick(on: row)

        // DL-F-004 基準：AとBの両方が選択されたままになる。
        #expect(selection == IndexSet([0, 1]))
    }

    // DL-F-005：複数選択の外にある行を右クリックすると、その行だけに選択が移る。
    @Test func rightClickOutsideSelectionSelectsOnlyClickedRow() throws {
        let selection = try selectionAfterRightClick(on: 2)

        // DL-F-005 基準：AとBの選択が外れ、Cだけが選択される。
        #expect(selection == IndexSet(integer: 2))
    }

    private func selectionAfterRightClick(on row: Int) throws -> IndexSet {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/ExplorerStoreTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["A", "B", "C"] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
        let store = ExplorerStore()
        store.selectedLocation = .local(directory)
        store.localTree.setRoot(directory)
        let coordinator = ExplorerOutlineView.Coordinator(
            store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let outline = NSOutlineView()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.allowsMultipleSelection = true
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        coordinator.update(basePath: nil, gitChanges: [:])
        try #require(outline.numberOfRows == 3)
        outline.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        try #require(outline.selectedRowIndexes == IndexSet([0, 1]))

        coordinator.selectContextRow(row, in: outline)
        return outline.selectedRowIndexes
    }
}

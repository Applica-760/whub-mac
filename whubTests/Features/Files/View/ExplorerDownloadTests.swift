import AppKit
import SwiftData
import Testing
import WhubClient
import WhubCore
@testable import whub

@Suite @MainActor
struct ExplorerDownloadTests {
    // DL-F-001：リモートのファイルとディレクトリの右クリックメニューからDownloadを選べる。
    // DL-F-002：ローカルの項目にはDownloadを表示しない。
    @Test(arguments: [false, true])
    func offersDownloadOnlyForRemoteItems(isDirectory: Bool) throws {
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        let url = URL(fileURLWithPath: "/repo/item", isDirectory: isDirectory)
        var downloaded = 0
        let remote = ExplorerContextMenu(
            location: .remote(hostID: host.persistentModelID, path: url.path),
            isDirectory: isDirectory, basePath: "/repo",
            onDownload: { downloaded += 1 }, onShowDiff: { _ in })
        let local = ExplorerContextMenu(
            location: .local(url), isDirectory: isDirectory, basePath: "/repo",
            onDownload: { downloaded += 1 }, onShowDiff: { _ in })

        // DL-F-001 基準：リモートではDownloadが表示されて有効で、選ぶと取得処理が呼ばれる。
        let index = try #require(remote.items.firstIndex { $0.title == "Download" })
        #expect(remote.items[index].isHidden == false && remote.items[index].isEnabled)
        remote.performActionForItem(at: index)
        #expect(downloaded == 1)

        // DL-F-002 基準：ローカルにはDownloadの項目がない。
        #expect(local.item(withTitle: "Download") == nil)
    }

    // DL-F-003：メニューを閉じるだけでは取得を依頼しない。転送や日時フォルダ作成の有無は未検証。
    @Test func dismissingContextMenuDoesNotRequestDownload() async throws {
        let (outline, _) = try await makeRemoteOutline()
        var requests = [[FileLocation]]()
        outline.onDownload = { requests.append($0) }
        let menu = try contextMenu(on: 0, in: outline)
        menu.cancelTracking()

        // DL-F-003 基準：Downloadを選ばずに閉じた場合、通知は0回。
        #expect(requests.isEmpty)
    }

    // DL-F-004：選択中のA・BのどちらからDownloadを選んでも両方をまとめて1回だけ通知する。
    // DL-F-005：選択外のCからDownloadを選ぶとCだけを通知する。
    @Test(arguments: [0, 1, 2])
    func downloadNotifiesOnceForContextSelection(_ row: Int) async throws {
        let (outline, root) = try await makeRemoteOutline()
        var requests = [[FileLocation]]()
        outline.onDownload = { requests.append($0) }
        let menu = try contextMenu(on: row, in: outline)
        let index = try #require(menu.items.firstIndex { $0.title == "Download" })
        try #require(requests.isEmpty)
        menu.performActionForItem(at: index)

        // DL-F-004・005 基準：Downloadの選択1回につき、確定した対象だけを一度に通知する。
        try #require(requests.count == 1)
        if row == 2 {
            #expect(requests[0] == [root.appending("C")])
        } else {
            #expect(requests[0].sorted { $0.path < $1.path } == [root.appending("A"), root.appending("B")])
        }
    }

    private func makeRemoteOutline() async throws -> (FileOutlineControl, FileLocation) {
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/repo")
        let store = ExplorerStore()
        store.selectedLocation = root
        store.remoteTree.update(source: .init(root: root, sessionID: ObjectIdentifier(host)), refreshID: 0) { _ in
            let entries = #"[{"name":"A","kind":"directory"},{"name":"B","kind":"file"},{"name":"C","kind":"file"}]"#
            return try JSONDecoder().decode([FilesAPI.FileEntry].self, from: Data(entries.utf8))
        }
        try #require(await testEventually { store.remoteTree.states[""] == .loaded })

        let coordinator = ExplorerOutlineView.Coordinator(
            store: store, onOpenTemporaryTab: { _ in }, onFileOpen: { _ in })
        let outline = FileOutlineControl(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.allowsMultipleSelection = true
        outline.store = store
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outlineView = outline
        outline.onSelectContextRow = { [weak outline] row in
            guard let outline else { return }
            coordinator.selectContextRow(row, in: outline)
        }
        coordinator.update(basePath: root.path, gitChanges: [:])
        outline.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        try #require(outline.selectedRowIndexes == IndexSet([0, 1]))
        return (outline, root)
    }

    private func contextMenu(on row: Int, in outline: FileOutlineControl) throws -> NSMenu {
        let rect = outline.rect(ofRow: row)
        let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   eventNumber: 0, clickCount: 1, pressure: 1))
        return try #require(outline.menu(for: event))
    }
}

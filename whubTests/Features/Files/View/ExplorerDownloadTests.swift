import AppKit
import SwiftData
import Testing
import WhubCore
@testable import whub

// DL-F-003：右クリックでメニューを開いて閉じるだけでは、転送を開始せず日時フォルダも作らない。
// DL-F-004：⌘クリックでAとBを選び、どちらかを右クリックすると選択が保たれ、Downloadで両方を一度に取得する。
// DL-F-005：AとBを選択中に選択外のCを右クリックし、Downloadを選ぶとCだけを取得する。
// 未作成：DL-F-003〜DL-F-005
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
}

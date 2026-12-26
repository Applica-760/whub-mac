import AppKit
import Foundation
import Testing
import WhubCore
@testable import whub

// DIFF-F-011：EditorViewでCmd+Dを実行すると、タブを増やさず本文表示が通常ビューと差分ビューで切り替わり、通常表示へ戻したときにカーソル位置・スクロール位置・入力フォーカスを復元する。
// DIFF-F-013：Diff Explorerの選択行は選択中タブが差分表示中のときのみ該当ファイルと同期し、通常Explorerツリーの選択は表示モードにかかわらず選択中タブのファイルと同期する。
// 未作成：DIFF-F-011, DIFF-F-013
// 実機確認：DIFF-F-011（アプリ全体のメニューバー接続からのCmd+D操作）
@Suite @MainActor
struct EditorDiffViewTests {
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
}

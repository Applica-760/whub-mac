import AppKit
import SwiftData
import SwiftUI
import Testing
import WebKit
import WhubCore
@testable import whub

@Suite @MainActor
struct TabBarTests {
    // TAB-F-012：EditorとBrowserで、名前の長さにかかわらずタブ全体が120ptになる。
    // TAB-F-013：長いタイトルだけを1行で末尾省略し、Diffの末尾も特別扱いしない。
    @Test(arguments: ["a", "VeryLongFileNameForTabLayout.swift"])
    func editorTabWidths(name: String) async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorTabTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data().write(to: url)
        let files = FilesStore()
        let editor = files.activeEditor
        editor.local.load(.local(url))
        editor.open(.local(url))
        try await waitForEditorTest { editor.file(for: .local(url)) != nil }

        // TAB-F-012 基準：ローカル、リモート、Diffのそれぞれで120pt。
        let fileTitle: Data? = try await checkEditor(files) { bar in
            #expect(bar.tabWidth == 120, "ローカル \(name)")
            try bar.checkTitle(truncated: name != "a")
            return name == "a" ? nil : try bar.title()
        }
        editor.close(.local(url))
        let root = try remoteRoot()
        let location = root.appending(name)
        editor.remote.load(location, root: root, write: { _, _, _, text in text }) { _, _, _ in "saved" }
        editor.open(location)
        try await waitForEditorTest { editor.file(for: location) != nil }
        try await checkEditor(files) { bar in
            #expect(bar.tabWidth == 120, "リモート \(name)")
            try bar.checkTitle(truncated: name != "a")
        }
        editor.close(location)
        files.openDiff(location)
        try await checkEditor(files) { bar in
            #expect(bar.tabWidth == 120, "Diff \(name)")
            try bar.checkTitle(truncated: name != "a")
            // TAB-F-013・017 基準：同じ長い名前なら「 · Diff」が省略され、通常タブと同じ先頭部分が残る。
            if let fileTitle {
                let diffTitle = try bar.title()
                #expect(diffTitle == fileTitle)
            }
        }
    }

    @Test(arguments: ["New", "A very long page title that will not fit"])
    func browserTabWidths(title: String) async throws {
        let store = BrowserStore()
        store.selectedSession.showsBookmarks = false
        let page = store.selectedSession.page
        for try await _ in page.load(html: "<title>\(title)</title>") {}
        try await waitForEditorTest { page.title == title }
        // TAB-F-012 基準：ページのタイトルが長くてもBrowserのタブは120pt。
        try await checkBar(BrowserView().environmentObject(store), width: 600) { bar in
            #expect(bar.tabWidth == 120)
            try bar.checkTitle(truncated: title != "New")
        }
    }

    // TAB-F-016：長いタイトルでもアイコンと閉じるボタンが欠けない。
    // TAB-F-017：Diffはarrow.left.arrow.rightを表示し、収まるときは「 · Diff」まで見える。
    @Test func diffPresentation() async throws {
        let root = try remoteRoot()
        let files = FilesStore()
        let reference = TabBarContainer(ids: [1], selection: 1, select: { _ in }, close: { _ in },
                                        canClose: { _ in true }, move: { _, _ in }, isShortcutTarget: { _ in false }) { _, _, _ in
            TabBar(title: "i · Diff", icon: Image(systemName: "arrow.left.arrow.right"),
                   isSelected: true, action: {}, closeAction: {})
        }
        // 同じ環境で見本を描画し、OSや配色ごとの画像ファイルを持たずに比較する。
        let expected = try await checkBar(reference, width: 400) { bar in
            try (icon: bar.icon(), title: bar.title(width: 42), close: bar.closeButton())
        }
        for name in ["i", "VeryLongFileNameForTabLayout.swift"] {
            files.openDiff(root.appending(name))
            try await checkEditor(files) { bar in
                // TAB-F-016・017 基準：長短どちらでも同じ矢印と閉じるボタンが見える。
                let icon = try bar.icon()
                let close = try bar.closeButton()
                #expect(icon == expected.icon)
                #expect(close == expected.close)
                if name == "i" {
                    // TAB-F-017 基準：短い名前には「 · Diff」が続く。
                    let title = try bar.title(width: 42)
                    #expect(title == expected.title)
                }
            }
            files.activeEditor.close(root.appending(name))
        }
    }

    // DIFF-F-010：差分表示中のタブはarrow.left.arrow.rightアイコンと「<名前> · Diff」を120pt幅で表示し、未保存編集がある場合は未保存ステータスも表示する。通常表示へ戻すと元のファイル表示へ戻る。
    // 実機確認：DIFF-F-010（ライト・ダークモードでの視認性）
    @Test func diffToggleShowsDiffIconAndPreservesUnsavedStatus() async throws {
        let root = try remoteRoot()
        let location = root.appending("i")
        let files = FilesStore()
        let editor = files.activeEditor
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        editor.remote.load(location, root: root, write: { _, _, _, text in text }) { _, _, _ in "saved" }
        editor.open(location)
        try await waitForEditorTest { editor.file(for: location) != nil }
        let file = try #require(editor.file(for: location))
        file.content = .text("edited")
        try #require(file.hasUnsavedChanges)

        func referenceBar(status: (Color, String)?) -> some View {
            TabBarContainer(ids: [1], selection: 1, select: { _ in }, close: { _ in },
                            canClose: { _ in true }, move: { _, _ in }, isShortcutTarget: { _ in false }) { _, _, _ in
                TabBar(title: "i · Diff", icon: Image(systemName: "arrow.left.arrow.right"),
                       isSelected: true, status: status, action: {}, closeAction: {})
            }
        }
        let expectedDiff = try await checkBar(referenceBar(status: (.primary, "未保存")), width: 400) { bar in
            try (icon: bar.icon(), title: bar.title(width: 42), statusDot: bar.closeButton())
        }
        let plainClose = try await checkBar(referenceBar(status: nil), width: 400) { try $0.closeButton() }
        try #require(expectedDiff.statusDot != plainClose)

        let normal = try await checkEditor(files) { bar in
            #expect(bar.tabWidth == 120)
            return try (icon: bar.icon(), title: bar.title(width: 42), statusDot: bar.closeButton())
        }
        #expect(normal.statusDot == expectedDiff.statusDot)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await checkEditor(files) { bar in
            // DIFF-F-010 基準：差分表示中はarrow.left.arrow.right・「i · Diff」・未保存ドット・120pt幅を表示する。
            let (icon, title, dot) = try (bar.icon(), bar.title(width: 42), bar.closeButton())
            #expect(bar.tabWidth == 120 && icon == expectedDiff.icon && title == expectedDiff.title)
            #expect(dot == expectedDiff.statusDot)
        }

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await checkEditor(files) { bar in
            // DIFF-F-010 基準：通常表示へ戻すと元のファイルアイコン・タイトル・未保存ドットへ戻る。
            let (icon, title, dot) = try (bar.icon(), bar.title(width: 42), bar.closeButton())
            #expect(bar.tabWidth == 120 && icon == normal.icon && title == normal.title)
            #expect(dot == expectedDiff.statusDot)
        }
    }

    // TAB-F-014：一時タブを確定し、選択や未保存状態が変わっても幅を維持する。
    @Test func editorTabStates() async throws {
        let files = FilesStore()
        let editor = files.activeEditor
        let root = try remoteRoot()
        let location = root.appending("a.md")
        editor.remote.load(location, root: root, write: { _, _, _, text in text }) { _, _, _ in "saved" }
        editor.openTemporaryTab(location)
        try await waitForEditorTest { editor.file(for: location) != nil }
        let file = try #require(editor.file(for: location))
        // TAB-F-014 基準：一時表示、確定、編集後の各状態で120pt。
        try await checkEditor(files) { bar in #expect(bar.tabWidth == 120, "一時表示") }
        editor.open(location)
        try await checkEditor(files) { bar in #expect(bar.tabWidth == 120, "確定") }
        file.content = .text("edited")
        try #require(file.hasUnsavedChanges)
        try await checkEditor(files) { bar in #expect(bar.tabWidth == 120, "未保存") }
        files.openDiff(root.appending("b.md"))
        try await checkEditor(files) { bar in
            #expect(bar.contentWidth(count: 2) == 240, "通常タブが未選択")
        }
        editor.select(location)
        try await checkEditor(files) { bar in
            #expect(bar.contentWidth(count: 2) == 240, "通常タブが選択中")
        }
    }

    // TAB-F-015：表示領域が狭いときはタブを縮めず、末尾まで横スクロールできる。
    @Test func scrollToLastTab() async throws {
        let root = try remoteRoot()
        let files = FilesStore()
        for name in ["a", "b", "c"] { files.openDiff(root.appending(name)) }
        try await checkEditor(files, width: 180) { bar in
            // TAB-F-015 基準：3枚とも120ptを保ち、スクロール後は右端まで見える。
            let clip = bar.scroll.contentView
            #expect(bar.contentWidth(count: 3) == 360)
            #expect(clip.documentVisibleRect.maxX < bar.document.frame.width)
            bar.document.scrollToVisible(CGRect(x: bar.document.bounds.maxX - 120, y: 0, width: 120, height: 1))
            #expect(clip.documentVisibleRect.minX > 0)
            #expect(clip.documentVisibleRect.maxX == bar.document.frame.width)
        }
    }

    private func remoteRoot() throws -> FileLocation {
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        return .remote(hostID: host.persistentModelID, path: "/repo")
    }

    private func checkEditor<Result>(_ files: FilesStore, width: CGFloat = 400,
                                     check: (Bar) throws -> Result) async throws -> Result {
        let view = EditorTabBarView(tabFocus: TabPaneFocus(), editorID: "test", onShowPreview: { _ in })
            .environmentObject(files.activeEditor).environmentObject(files.git).environmentObject(files)
        return try await checkBar(view, width: width, check: check)
    }

    @MainActor private struct Bar {
        let scroll: NSScrollView
        let document: NSView
        let layouts: [Text.Layout]

        var tabWidth: CGFloat { contentWidth(count: 1) }

        func checkTitle(truncated: Bool) throws {
            // TAB-F-013 基準：タイトルが1行で表示され、長い名前だけが省略される。
            try #require(layouts.count == 1)
            let layout = layouts[0]
            #expect(layout.count == 1)
            #expect(layout.isTruncated == truncated)
            try #require(layout.first?.isEmpty == false)
        }

        // タブ両端の16ptのアイコンと、その間のタイトルを別々に比較する。
        func icon() throws -> Data { try image(x: 14, width: 16) }
        func closeButton() throws -> Data { try image(x: document.bounds.maxX - 26, width: 16) }
        func title(width: CGFloat = 52) throws -> Data { try image(x: 38, width: width) }

        private func image(x: CGFloat, width: CGFloat) throws -> Data {
            let rect = CGRect(x: x, y: document.bounds.midY - 8, width: width, height: 16)
            let bitmap = try #require(document.bitmapImageRepForCachingDisplay(in: rect))
            document.cacheDisplay(in: rect, to: bitmap)
            let pixels = Set((0..<bitmap.pixelsWide).flatMap { x in
                (0..<bitmap.pixelsHigh).compactMap { y in bitmap.colorAt(x: x, y: y)?.description }
            })
            try #require(pixels.count > 1)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }

        func contentWidth(count: Int) -> CGFloat {
            // 左右の余白とタブ間の隙間は各4pt。
            document.frame.width - CGFloat(count + 1) * 4
        }
    }

    private func checkBar<Result>(_ view: some View, width: CGFloat, check: (Bar) throws -> Result) async throws -> Result {
        var layouts: [Text.Layout] = []
        let host = NSHostingView(rootView: view.onPreferenceChange(Text.LayoutKey.self) {
            layouts = $0.map(\.layout)
        })
        host.sizingOptions = []
        let window = TabTestWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return tabTestViews(in: host, of: NSScrollView.self).contains { $0.documentView != nil }
        }
        let scroll = try #require(tabTestViews(in: host, of: NSScrollView.self).first { $0.documentView != nil })
        let document = try #require(scroll.documentView)
        return try check(Bar(scroll: scroll, document: document, layouts: layouts))
    }
}

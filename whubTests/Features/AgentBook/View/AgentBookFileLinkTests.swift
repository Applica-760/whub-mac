import AppKit
import SwiftData
import SwiftUI
import Testing
import WhubCore
@testable import WhubAgent
@testable import whub

// ABL-F-003：移動先で既に開いているファイルは、タブを複製せずに選択する。
// ABL-F-004：移動元と移動先の既存タブと未保存の編集内容を保持する。
// ABL-F-005：ローカルとリモート、異なるリモートHostに同じパスがあっても、セッションのHostのファイルを開く。
// ABL-F-011：ファイルの読み込みに失敗した場合は、移動先のタブにエラーを表示する。
// ABL-F-012：ローカルHostが未登録の場合は、Explorerの選択を変えずに現在のEditorでリンク先を開く。
// 未作成：ABL-F-012
// 未検証：ABL-F-003〜ABL-F-004はリンクから移動したときのタブの再利用と未保存内容の保持。
// 未検証：ABL-F-005は選択中のExplorerとセッションのHostが異なる場合のリンク先。
// 未検証：ABL-F-011はリンク先の読み込みに失敗したときのタブ上のエラー表示。
// 実機確認：ABL-F-005は実際のリモートHostで同じパスのファイルを開き、表示内容を照合する。
@Suite @MainActor
struct AgentBookFileLinkTests {
    @Test(arguments: [true, false])
    func opensFileInDestinationProject(relative: Bool) async throws {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/AgentBookFileLinkTests/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let container = try AgentBookTestHelpers.workspaceContainer(localBasePath: base.path)
        let context = container.mainContext
        let localHost = try #require(try HostStore(context: context).fetchHosts().first as? LocalHost)
        let projects = try ["a", "b"].map { try ProjectStore(context: context).add(name: $0, gitURL: nil, host: localHost) }
        let source = URL(fileURLWithPath: projects[0].path, isDirectory: true)
        let destination = URL(fileURLWithPath: projects[1].path, isDirectory: true)
        let file = destination.appendingPathComponent("src/main.swift")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("let value = 1".utf8).write(to: file)

        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        let files = FilesStore()
        let explorer = files.explorer
        explorer.startWatching()
        defer { explorer.stopWatching() }
        explorer.selectedLocation = .local(source)
        await explorer.update(projects: projects, hosts: [localHost], connections: connections,
                              servers: servers, refreshID: 0, context: context)
        try #require(explorer.locations.contains(.local(destination)))
        try #require(explorer.selectedLocation == .local(source))
        let sourceEditor = files.activeEditor

        let session = AgentStore(kind: .codex, target: .local(
            host: localHost, runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() })
        ))
        defer { session.disconnect() }
        await session.connect(directory: destination.path)
        try #require(session.directory == destination.path)
        let focus = AgentBookFocus()
        let hostingView = NSHostingView(rootView: AgentBookExchangeView(
            store: session, agentName: "Codex", spread: .constant(0), pageCountChanged: { _ in }, focus: focus
        ).environmentObject(files).environmentObject(connections).environmentObject(servers)
            .environmentObject(FeaturePageStore()).modelContainer(container))
        // ABL-F-006：相対リンクもセッションの作業ディレクトリ基準で解決し、クリック経路で開く。
        let link = relative ? try #require(URL(string: "src/main.swift")) : file
        try await click(link, in: hostingView, focus: focus)

        // ABL-F-001：別Projectのファイルリンクを開くと、Explorerがクリック前のAからファイルが属するBに切り替わる。
        #expect(explorer.selectedLocation == .local(destination))
        // ABL-F-002：移動先BのEditorだけに通常タブが開き、対象ファイルが選択される。
        #expect(files.activeEditor !== sourceEditor)
        #expect(files.activeEditor.tabs == [.local(file)])
        #expect(files.activeEditor.selectedTab == .local(file))
        #expect(files.activeEditor.temporaryTab == nil)
        #expect(sourceEditor.tabs.isEmpty)
        files.activeEditor.close(.local(file))
    }

    private func click(_ link: URL, in hostingView: NSView, focus: AgentBookFocus) async throws {
        let window = TestKeyWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = hostingView
        try await waitUntil {
            hostingView.layoutSubtreeIfNeeded()
            return (focus.readingView as? AgentBookTextSurface)?.openLink != nil
        }
        let surface = try #require(focus.readingView as? AgentBookTextSurface)
        try #require(surface.textView(NSTextView(), clickedOnLink: link, at: 0))
    }
}

import AppKit
import SwiftData
import SwiftUI
import Testing
import WhubCore
@testable import WhubAgent
@testable import whub

@Suite @MainActor
struct AgentBookFileLinkTests {
    @Test(arguments: [true, false])
    func opensFileInDestinationProject(relative: Bool) async throws {
        try await withProjects { files, source, destination, file, _, openLink in
            try #require(files.explorer.selectedLocation == .local(source))
            let sourceEditor = files.activeEditor
            // ABL-F-006：相対リンクもセッションの作業ディレクトリ基準で解決し、クリック経路で開く。
            let link = relative ? try #require(URL(string: "src/main.swift")) : file
            try await openLink(link)

            // ABL-F-001：別Projectのファイルリンクを開くと、Explorerがクリック前のAからファイルが属するBに切り替わる。
            #expect(files.explorer.selectedLocation == .local(destination))
            // ABL-F-002：移動先BのEditorだけに通常タブが開き、対象ファイルが選択される。
            #expect(files.activeEditor !== sourceEditor)
            #expect(files.activeEditor.tabs == [.local(file)])
            #expect(files.activeEditor.selectedTab == .local(file))
            #expect(files.activeEditor.temporaryTab == nil)
            #expect(sourceEditor.tabs.isEmpty)
            files.activeEditor.close(.local(file))
        }
    }

    @Test func reusesDestinationTabAndPreservesEdits() async throws {
        try await withProjects { files, source, destination, file, openFile, openLink in
            let original = source.appendingPathComponent("original.swift")
            let other = destination.appendingPathComponent("other.swift")
            for url in [original, other] {
                try Data("saved".utf8).write(to: url)
            }
            let sourceEditor = files.activeEditor
            let sourceDocument = try await openFile(original)
            sourceDocument.content = .text("unsaved source")

            files.explorer.selectedLocation = .local(destination)
            let destinationEditor = files.activeEditor
            let destinationDocument = try await openFile(file)
            destinationDocument.content = .text("unsaved destination")
            _ = try await openFile(other)
            try #require(destinationEditor.selectedTab == .local(other))

            files.explorer.selectedLocation = .local(source)
            try await openLink(file)

            // ABL-F-003：移動先のタブ順と件数を保ち、開いていた対象ファイルを選択する。
            #expect(files.activeEditor.tabs == [.local(file), .local(other)])
            #expect(files.activeEditor.selectedTab == .local(file))

            // ABL-F-004：Projectを往復しても元のタブと両Projectの未保存内容を保持する。
            files.explorer.selectedLocation = .local(source)
            #expect(files.activeEditor.tabs == [.local(original)])
            let restoredSource = try #require(files.activeEditor.file(for: .local(original)))
            guard case let .text(sourceText) = restoredSource.content else {
                Issue.record("移動元のテキストが保持されていない")
                return
            }
            #expect(sourceText == "unsaved source")
            #expect(restoredSource.hasUnsavedChanges)

            files.explorer.selectedLocation = .local(destination)
            #expect(files.activeEditor.tabs == [.local(file), .local(other)])
            let restoredDestination = try #require(files.activeEditor.file(for: .local(file)))
            guard case let .text(destinationText) = restoredDestination.content else {
                Issue.record("移動先のテキストが保持されていない")
                return
            }
            #expect(destinationText == "unsaved destination")
            #expect(restoredDestination.hasUnsavedChanges)

            restoredSource.content = .text(try #require(restoredSource.savedSource))
            restoredDestination.content = .text(try #require(restoredDestination.savedSource))
            sourceEditor.close(.local(original))
            destinationEditor.close(.local(file))
            destinationEditor.close(.local(other))
        }
    }

    @Test func opensFileInWorktreeInsteadOfParentProject() async throws {
        try await withProjects(worktreeIssue: 213) { files, _, destination, file, openFile, openLink in
            let worktree = destination.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("worktrees/b-213", isDirectory: true)
            let worktreeFile = worktree.appendingPathComponent("src/main.swift")
            try #require(files.explorer.locations.contains(.local(worktree)))
            files.explorer.selectedLocation = .local(destination)
            let parentEditor = files.activeEditor
            _ = try await openFile(file)
            defer { parentEditor.close(.local(file)) }

            try await openLink(worktreeFile)
            let editor = files.activeEditor
            defer { editor.close(.local(worktreeFile)) }

            // ABL-F-007：Explorerがworktreeに切り替わり、同名ファイルをworktreeのタブで開く。
            #expect(files.explorer.selectedLocation == .local(worktree))
            #expect(editor !== parentEditor)
            #expect(editor.tabs == [.local(worktreeFile)])
            #expect(editor.selectedTab == .local(worktreeFile))
            #expect(parentEditor.tabs == [.local(file)])
        }
    }

    @Test(arguments: ["docs/a.md", "projects/unregistered/a.swift", "projects/hidden/a.swift", "../outside"])
    func opensUnmanagedFileInSessionBasePath(path: String) async throws {
        try await withProjects(prepare: { base, store, host in
            _ = try store.add(name: "hidden", gitURL: nil, host: host, isVisibleInExplorer: false)
            try FileManager.default.createDirectory(at: base.appendingPathComponent("projects/hidden"),
                                                    withIntermediateDirectories: true)
        }) { files, source, _, _, _, openLink in
            let base = source.deletingLastPathComponent().deletingLastPathComponent()
            let file = path == "../outside"
                ? base.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".swift")
                : base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("let value = 3".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let sourceEditor = files.activeEditor
            try #require(files.explorer.selectedLocation == .local(source))

            try await openLink(file)
            let editor = files.activeEditor
            defer { editor.close(.local(file)) }

            // ABL-F-008：所属先のないファイルはセッションのHostのBasePathに紐づくタブで開く。
            #expect(files.explorer.selectedLocation == .local(base))
            #expect(editor !== sourceEditor)
            #expect(editor.tabs == [.local(file)])
            #expect(editor.selectedTab == .local(file))
            #expect(sourceEditor.tabs.isEmpty)
        }
    }

    @Test func keepsCurrentEditorWhenLocalHostIsUnregistered() async throws {
        let directory = testDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("a.swift")
        try Data("let value = 4".utf8).write(to: file)
        let container = try AgentBookTestHelpers.workspaceContainer()
        let remote = try HostStore(context: container.mainContext).addRemote(
            name: "remote", basePath: "/workspace", hostname: "unused", user: "test", identityFile: ""
        )
        let files = FilesStore()
        let selected = FileLocation.remote(hostID: remote.persistentModelID, path: remote.basePath)
        files.explorer.selectedLocation = selected
        let editor = files.activeEditor
        defer { editor.close(.local(file)) }
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)

        try await withLinkHandler(target: testAgentTarget(TestAgentSession()), directory: directory, context: container.mainContext,
                                  workspace: (files, connections, servers)) { openLink in
            try await openLink(file)
        }

        // ABL-F-012：ローカルHost未登録時は選択中のExplorerとEditorを維持してリンク先を開く。
        #expect(files.explorer.selectedLocation == selected)
        #expect(files.activeEditor === editor)
        #expect(editor.selectedTab == .local(file))
    }

    enum RemoteLink: String, CaseIterable {
        case project = "projects/app"
        case worktree = "worktrees/app-213"
        case basePath = "docs"
        case outside = "../outside"

        func workspace(in base: URL) -> URL {
            switch self {
            case .project, .worktree: base.appendingPathComponent(rawValue, isDirectory: true)
            case .basePath, .outside: base
            }
        }
    }

    @Test(arguments: RemoteLink.allCases)
    func opensLinkOnSessionHost(_ link: RemoteLink) async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("base", isDirectory: true)
        let file = base.appendingPathComponent(link.rawValue).appendingPathComponent("a.swift").standardizedFileURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: file)
        let fixture = try await RemoteAgentFixture(basePath: base.path)
        defer { Task { await fixture.tearDown() } }
        let other = try await fixture.addRemoteHost(name: "other")
        let context = fixture.container.mainContext
        let local = try HostStore(context: context).addLocal(name: "local", basePath: base.path)
        let hosts: [WhubCore.Host] = [local, fixture.host, other.host]
        let projects = try hosts.map { try ProjectStore(context: context).add(name: "app", gitURL: nil, host: $0) }
        fixture.server.fileResponse = fileResponses(base: base, file: file, text: "session host")
        other.server.fileResponse = fileResponses(base: base, file: file, text: "other host")

        let files = FilesStore()
        let explorer = files.explorer
        explorer.startWatching()
        defer { explorer.stopWatching() }
        await explorer.update(projects: projects, hosts: hosts, connections: fixture.connections,
                              servers: fixture.servers, refreshID: 0, context: context)
        let destination = FileLocation.remote(hostID: fixture.host.persistentModelID, path: link.workspace(in: base).path)
        let otherWorkspace = FileLocation.remote(hostID: other.host.persistentModelID, path: destination.path)
        try await waitUntil { explorer.locations.contains(destination) && explorer.locations.contains(otherWorkspace) }
        let source: FileLocation = link == .project
            ? .local(base.appendingPathComponent("projects/app", isDirectory: true)) : otherWorkspace
        try #require(explorer.locations.contains(source))
        explorer.selectedLocation = source
        let sourceEditor = files.activeEditor

        try await withLinkHandler(target: fixture.target, directory: base, context: context,
                                  workspace: (files, fixture.connections, fixture.servers)) { openLink in
            try await openLink(file)
        }
        let location = FileLocation.remote(hostID: fixture.host.persistentModelID, path: file.path)
        let editor = files.activeEditor
        defer { editor.close(location) }

        // ABL-F-005：同じパスでもセッションのHostのExplorerとタブが選ばれ、そのHostの本文が表示される。
        // ABL-F-001・002・007・008のリモート経路も確認する。
        #expect(explorer.selectedLocation == destination)
        #expect(editor !== sourceEditor)
        #expect(editor.tabs == [location])
        #expect(editor.selectedTab == location)
        #expect(editor.temporaryTab == nil)
        try await waitUntil { editor.file(for: location) != nil }
        #expect(editor.file(for: location)?.textStorage.string == "session host")
    }

    private func fileResponses(base: URL, file: URL, text: String) -> (String, [String: String]) throws -> (Int, Data) {
        { endpoint, query in
            guard let root = query["root"] else { return (400, Data()) }
            switch endpoint {
            case "files/list":
                let entries: [[String: String]]
                switch root {
                case base.appendingPathComponent("projects").path: entries = [["name": "app", "kind": "directory"]]
                case base.appendingPathComponent("worktrees").path: entries = [["name": "app-213", "kind": "directory"]]
                default: entries = []
                }
                return (200, try JSONEncoder().encode(entries))
            case "files/read":
                guard let path = query["path"],
                      URL(fileURLWithPath: root).appendingPathComponent(path).standardizedFileURL.path == file.path
                else { return (404, Data()) }
                return (200, try JSONEncoder().encode(["text": text]))
            default:
                return (404, Data())
            }
        }
    }

    private func testDirectory() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/AgentBookFileLinkTests/" + UUID().uuidString, isDirectory: true)
    }

    private func withProjects(
        worktreeIssue: Int? = nil,
        prepare: (URL, ProjectStore, LocalHost) throws -> Void = { _, _, _ in },
        _ exercise: (FilesStore, URL, URL, URL, (URL) async throws -> EditContentStore, (URL) async throws -> Void)
            async throws -> Void
    ) async throws {
        let base = testDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let container = try AgentBookTestHelpers.workspaceContainer(localBasePath: base.path)
        let context = container.mainContext
        let localHost = try #require(try HostStore(context: context).fetchHosts().first as? LocalHost)
        let projectStore = ProjectStore(context: context)
        let projects = try ["a", "b"].map { try projectStore.add(name: $0, gitURL: nil, host: localHost) }
        try prepare(base, projectStore, localHost)
        let source = URL(fileURLWithPath: projects[0].path, isDirectory: true)
        let destination = URL(fileURLWithPath: projects[1].path, isDirectory: true)
        let file = destination.appendingPathComponent("src/main.swift")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("let value = 1".utf8).write(to: file)
        if let worktreeIssue {
            let worktree = URL(fileURLWithPath: projects[1].worktreePath(issueNumber: worktreeIssue), isDirectory: true)
            let worktreeFile = worktree.appendingPathComponent("src/main.swift")
            try FileManager.default.createDirectory(at: worktreeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("let value = 2".utf8).write(to: worktreeFile)
        }

        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        let files = FilesStore()
        let explorer = files.explorer
        explorer.startWatching()
        defer { explorer.stopWatching() }
        explorer.selectedLocation = .local(source)
        await explorer.update(projects: try projectStore.fetchProjects(), hosts: [localHost], connections: connections,
                              servers: servers, refreshID: 0, context: context)
        try #require(explorer.locations.contains(.local(destination)))

        let target = AgentExecutionTarget.local(host: localHost, runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }))
        try await withLinkHandler(target: target, directory: destination, context: context,
                                  workspace: (files, connections, servers)) { openLink in
            try await exercise(files, source, destination, file, { url in
                let location = FileLocation.local(url)
                let editor = files.activeEditor
                files.open(location, hosts: [localHost], connections: connections, servers: servers)
                try await waitUntil { editor.local.fileStores[location]?.isLoading == false }
                return try #require(editor.file(for: location))
            }, openLink)
        }
    }

    private func withLinkHandler(
        target: AgentExecutionTarget, directory: URL, context: ModelContext,
        workspace: (files: FilesStore, connections: RemoteConnectionStore, servers: RemoteServerStore),
        _ exercise: (@escaping (URL) async throws -> Void) async throws -> Void
    ) async throws {
        let session = AgentStore(kind: .codex, target: target)
        defer { session.disconnect() }
        await session.connect(directory: directory.path)
        try #require(session.directory == directory.path)
        let focus = AgentBookFocus()
        let hostingView = NSHostingView(rootView: AgentBookExchangeView(
            store: session, agentName: "Codex", spread: .constant(0), pageCountChanged: { _ in }, focus: focus
        ).environmentObject(workspace.files).environmentObject(workspace.connections).environmentObject(workspace.servers)
            .environmentObject(FeaturePageStore()).environment(\.modelContext, context))
        try await exercise { link in
            try await click(link, in: hostingView, focus: focus)
        }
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

// ABL-F-011：読込失敗時は移動先のタブにエラーを表示する。
// 未検証：Editorにエラーの文言が表示されることは実際のアプリ画面で確認する。
extension AgentBookFileLinkTests {
    @Test func keepsDestinationTabOnMissingLocalFile() async throws {
        try await withProjects { files, _, destination, _, _, openLink in
            let missing = destination.appendingPathComponent("missing.swift")
            let location = FileLocation.local(missing)
            try await openLink(missing)
            let editor = files.activeEditor
            defer { editor.close(location) }
            let state = try #require(editor.local.fileStores[location])
            try await waitUntil { !state.isLoading }
            guard case let .error(message) = state.document.content, !message.isEmpty else {
                Issue.record("存在しないファイルの読込エラーがない")
                return
            }
            // ABL-F-011：ローカルの読込失敗後も移動先と対象タブが選択され、エラー内容を保持する。
            #expect(files.explorer.selectedLocation == .local(destination))
            #expect(editor.selectedTab == location)
        }
    }

    @Test func keepsDestinationTabOnRemoteReadFailure() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let context = fixture.container.mainContext
        let project = try ProjectStore(context: context).add(name: "app", gitURL: nil, host: fixture.host)
        let base = URL(fileURLWithPath: fixture.host.basePath, isDirectory: true)
        let file = URL(fileURLWithPath: project.path).appendingPathComponent("denied.swift")
        let listResponse = fileResponses(base: base, file: file, text: "")
        let message = "リモートファイルを読み込めません"
        fixture.server.fileResponse = { endpoint, query in
            guard endpoint == "files/read" else { return try listResponse(endpoint, query) }
            return (500, try JSONEncoder().encode(["error": ["code": "operation_failed", "message": message]]))
        }
        let files = FilesStore()
        let explorer = files.explorer
        explorer.startWatching()
        defer { explorer.stopWatching() }
        await explorer.update(projects: [project], hosts: [fixture.host], connections: fixture.connections,
                              servers: fixture.servers, refreshID: 0, context: context)
        let hostID = fixture.host.persistentModelID
        let destination = FileLocation.remote(hostID: hostID, path: project.path)
        try await waitUntil { explorer.locations.contains(destination) }
        try await withLinkHandler(target: fixture.target, directory: base, context: context,
                                  workspace: (files, fixture.connections, fixture.servers)) { openLink in
            try await openLink(file)
        }
        let location = FileLocation.remote(hostID: hostID, path: file.path)
        let editor = files.activeEditor
        defer { editor.close(location) }
        // ABL-F-011：リモートの読込失敗後も移動先と対象タブが選択され、応答のエラー内容を保持する。
        #expect(explorer.selectedLocation == destination)
        #expect(editor.selectedTab == location)
        try await waitUntil(timeout: .seconds(3)) {
            if case .failed = editor.remote.states[location] { return true }
            return false
        }
        guard case let .failed(errorMessage) = editor.remote.states[location] else {
            Issue.record("リモートの読込エラーがない")
            return
        }
        #expect(errorMessage.contains(message))
    }

    @Test func revealsNestedFileInDestinationTree() async throws {
        try await withProjects { files, source, destination, file, _, openLink in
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
            try await openLink(file)
            try #require(explorer.selectedLocation == .local(destination))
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

    @Test(arguments: ["projects/unregistered", "projects/hidden", "../outside"])
    func opensFileWithoutSelectingATreeRow(folder: String) async throws {
        try await withProjects(prepare: { _, store, host in
            _ = try store.add(name: "hidden", gitURL: nil, host: host, isVisibleInExplorer: false)
        }) { files, source, _, _, _, openLink in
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
            try await openLink(file)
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

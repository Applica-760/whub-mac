import Foundation
import SwiftData
import Testing
import WhubCore
@testable import whub

@Suite @MainActor
struct FilesLinkTests {
    @Test func reusesDestinationTabAndPreservesEdits() async throws {
        try await AgentBookFileLinkFixture.withProjects { fixture in
            let files = fixture.files
            let source = fixture.source
            let destination = fixture.destination
            let file = fixture.file
            let original = source.appendingPathComponent("original.swift")
            let other = destination.appendingPathComponent("other.swift")
            for url in [original, other] {
                try Data("saved".utf8).write(to: url)
            }
            let sourceEditor = files.activeEditor
            let sourceDocument = try await fixture.openFile(original)
            sourceDocument.content = .text("unsaved source")

            files.explorer.selectedLocation = .local(destination)
            let destinationEditor = files.activeEditor
            let destinationDocument = try await fixture.openFile(file)
            destinationDocument.content = .text("unsaved destination")
            _ = try await fixture.openFile(other)
            try #require(destinationEditor.selectedTab == .local(other))

            files.explorer.selectedLocation = .local(source)
            fixture.openLink(file)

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
        try await AgentBookFileLinkFixture.withProjects(worktreeIssue: 213) { fixture in
            let files = fixture.files
            let destination = fixture.destination
            let file = fixture.file
            let worktree = destination.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("worktrees/b-213", isDirectory: true)
            let worktreeFile = worktree.appendingPathComponent("src/main.swift")
            try #require(files.explorer.locations.contains(.local(worktree)))
            files.explorer.selectedLocation = .local(destination)
            let parentEditor = files.activeEditor
            _ = try await fixture.openFile(file)
            defer { parentEditor.close(.local(file)) }

            fixture.openLink(worktreeFile)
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
        try await AgentBookFileLinkFixture.withProjects(prepare: { base, store, host in
            _ = try store.add(name: "hidden", gitURL: nil, host: host, isVisibleInExplorer: false)
            try FileManager.default.createDirectory(at: base.appendingPathComponent("projects/hidden"),
                                                    withIntermediateDirectories: true)
        }) { fixture in
            let files = fixture.files
            let source = fixture.source
            let base = source.deletingLastPathComponent().deletingLastPathComponent()
            let file = path == "../outside"
                ? base.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".swift")
                : base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("let value = 3".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let sourceEditor = files.activeEditor
            try #require(files.explorer.selectedLocation == .local(source))

            fixture.openLink(file)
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
        let directory = AgentBookFileLinkFixture.testDirectory()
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

        files.openLocalLink(file, host: nil, connections: connections, servers: servers)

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
        let directory = AgentBookFileLinkFixture.testDirectory()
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
        fixture.server.fileResponse = AgentBookFileLinkFixture.fileResponses(base: base, file: file, text: "session host")
        other.server.fileResponse = AgentBookFileLinkFixture.fileResponses(base: base, file: file, text: "other host")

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

        if link == .project {
            try await AgentBookFileLinkFixture.withLinkHandler(
                target: fixture.target, directory: base, context: context,
                workspace: (files, fixture.connections, fixture.servers)
            ) { openLink in
                try await openLink(file)
            }
        } else {
            files.openRemoteLink(file.path, host: fixture.host, connections: fixture.connections, servers: fixture.servers)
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

    @Test func keepsDestinationTabOnMissingLocalFile() async throws {
        try await AgentBookFileLinkFixture.withProjects { fixture in
            let files = fixture.files
            let destination = fixture.destination
            let missing = destination.appendingPathComponent("missing.swift")
            let location = FileLocation.local(missing)
            fixture.openLink(missing)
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
        let listResponse = AgentBookFileLinkFixture.fileResponses(base: base, file: file, text: "")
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
        files.openRemoteLink(file.path, host: fixture.host, connections: fixture.connections, servers: fixture.servers)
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
}

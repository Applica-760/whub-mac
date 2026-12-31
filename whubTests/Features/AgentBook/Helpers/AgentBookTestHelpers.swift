import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import WhubAgent
@testable import WhubCore
@testable import whub

@MainActor
enum AgentBookTestHelpers {
    static func workspaceContainer(localBasePath: String? = nil) throws -> ModelContainer {
        let container = try testModelContainer(autosaveEnabled: true)
        if let localBasePath {
            container.mainContext.insert(LocalHost(name: "Local", basePath: localBasePath))
            try container.mainContext.save()
        }
        return container
    }

    static func renderedTexts(in root: AnyObject) -> Set<String> {
        var texts = Set<String>()
        var visited = Set<ObjectIdentifier>()
        func collect(_ element: AnyObject) {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return }
            if let accessibility = element as? any NSAccessibilityProtocol {
                if let value = accessibility.accessibilityValue() as? String, !value.isEmpty { texts.insert(value) }
                if let label = accessibility.accessibilityLabel(), !label.isEmpty { texts.insert(label) }
                if let title = accessibility.accessibilityTitle(), !title.isEmpty { texts.insert(title) }
                for child in accessibility.accessibilityChildren() ?? [] { collect(child as AnyObject) }
            }
            if let nsView = element as? NSView {
                for subview in nsView.subviews { collect(subview) }
            }
        }
        collect(root)
        return texts
    }
}

@MainActor
struct AgentBookFileLinkFixture {
    let files: FilesStore
    let source: URL
    let destination: URL
    let file: URL
    private let host: LocalHost
    private let context: ModelContext
    private let connections: RemoteConnectionStore
    private let servers: RemoteServerStore

    func openFile(_ url: URL) async throws -> EditContentStore {
        let location = FileLocation.local(url)
        let editor = files.activeEditor
        files.open(location, hosts: [host], connections: connections, servers: servers)
        try await waitUntil { editor.local.fileStores[location]?.isLoading == false }
        return try #require(editor.file(for: location))
    }

    func openLink(_ url: URL) {
        files.openLocalLink(url, host: host, connections: connections, servers: servers)
    }

    func clickLink(_ url: URL) async throws {
        let target = AgentExecutionTarget.local(host: host, runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }))
        try await Self.withLinkHandler(target: target, directory: destination, context: context,
                                       workspace: (files, connections, servers)) { openLink in
            try await openLink(url)
        }
    }

    static func fileResponses(base: URL, file: URL, text: String) -> (String, [String: String]) throws -> (Int, Data) {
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

    static func testDirectory() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/AgentBookFileLinkTests/" + UUID().uuidString, isDirectory: true)
    }

    static func withProjects(
        worktreeIssue: Int? = nil,
        prepare: (URL, ProjectStore, LocalHost) throws -> Void = { _, _, _ in },
        _ exercise: (AgentBookFileLinkFixture) async throws -> Void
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

        try await exercise(Self(files: files, source: source, destination: destination, file: file,
                                host: localHost, context: context, connections: connections, servers: servers))
    }

    static func withLinkHandler(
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

    private static func click(_ link: URL, in hostingView: NSView, focus: AgentBookFocus) async throws {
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

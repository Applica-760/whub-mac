import AppKit
import SwiftUI
import Foundation
import Testing
import WhubCore
import WhubGit
@testable import whub

@Suite @MainActor
struct GitViewTests {
    @Test func gitMetadataChangeUpdatesDisplayedDiffAfterCommit() async throws {
        let fixture = try await GitTestFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let files = FilesStore()
        files.git.setRoot(fixture.first)
        files.git.refresh()
        try await waitForGitTest { files.git.isRepository }
        #expect(files.git.headTree == nil)
        let location = FileLocation.local(fixture.firstFile)
        files.open(location, hosts: [], connections: RemoteConnectionStore(), servers: RemoteServerStore(connections: RemoteConnectionStore()))
        try await waitForGitTest { files.activeEditor.file(for: location) != nil }
        let document = try #require(files.activeEditor.file(for: location))
        let host = NSHostingView(rootView: EditorView()
            .environmentObject(files).environmentObject(files.activeEditor).environmentObject(files.git))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        host.layoutSubtreeIfNeeded()
        defer { withExtendedLifetime(host) {} }
        try await waitForGitTest {
            document.editorViews.views.values.contains {
                ($0.verticalRulerView as? LineNumberRulerView)?.hunks.isEmpty == false
            }
        }
        let ruler = try #require(document.editorViews.views.values.first?.verticalRulerView as? LineNumberRulerView)
        try await fixture.git(["add", "first.swift"], at: fixture.first)
        try await fixture.git(["commit", "--quiet", "-m", "baseline"], at: fixture.first)
        let diskRevision = try #require(files.activeEditor.local.fileStores[location]).diskRevision
        files.git.handleFileChanges(.changed([
            .init(path: fixture.first.appendingPathComponent(".git/HEAD").path, flags: 0)
        ]), worktreeChanged: false, root: fixture.first)
        try await waitForGitTest { files.git.headTree != nil }
        try await waitForGitTest { ruler.hunks.isEmpty }
        #expect(files.activeEditor.local.fileStores[location]?.diskRevision == diskRevision)
        files.activeEditor.close(.file(location))
    }
}

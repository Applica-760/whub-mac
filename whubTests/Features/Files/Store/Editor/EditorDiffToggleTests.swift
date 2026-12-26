import Foundation
import SwiftData
import Testing
import WhubCore
@testable import whub

@Suite @MainActor
struct EditorDiffToggleTests {
    // DIFF-F-001：通常表示のファイルタブで差分表示へ切り替えると、タブ数を増やさず同じタブ位置のまま差分表示モードになる（ローカル・リモート）。
    // DIFF-F-002：差分表示中のタブで通常表示へ切り替えると、同じタブのまま通常表示へ戻り、ローカルの差分監視（LocalDiffStore）を解放する。
    @Test func togglesDiffInPlaceForLocalAndRemoteTabs() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = try writeFile("first.swift", content: "let a = 1\n", in: directory)
        let secondURL = try writeFile("second.swift", content: "let b = 2\n", in: directory)
        let first = FileLocation.local(firstURL)
        let second = FileLocation.local(secondURL)
        let (files, connections, servers) = makeStores()
        let editor = files.activeEditor

        files.open(first, hosts: [], connections: connections, servers: servers)
        files.open(second, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores.values.allSatisfy { !$0.isLoading } }
        editor.select(first)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-001 基準：ローカルでタブ数・位置を変えず選択中タブのみ差分表示になり、LocalDiffStoreが作成される。
        #expect(editor.tabs == [first, second] && editor.selectedTab == first)
        #expect(editor.isShowingDiff(first) && !editor.isShowingDiff(second))
        #expect(editor.local.diffStores[firstURL.standardizedFileURL] != nil)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-002 基準：同一タブのまま通常表示へ戻り、ローカルの差分監視が解放される。
        #expect(editor.tabs == [first, second] && !editor.isShowingDiff(first))
        #expect(editor.local.diffStores[firstURL.standardizedFileURL] == nil)

        let remoteRoot = try makeRemoteRoot()
        let remoteFile = remoteRoot.appending("remote.swift")
        editor.remote.load(remoteFile, root: remoteRoot, write: { _, _, _, text in text }) { _, _, _ in "saved" }
        editor.open(remoteFile)
        try await waitForEditorTest { editor.file(for: remoteFile) != nil }

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-001 基準：リモートでもタブを増やさず同一タブのまま差分表示へ切り替わる。
        #expect(editor.tabs == [first, second, remoteFile] && editor.isShowingDiff(remoteFile))

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-002 基準：リモートでも同一タブのまま通常表示へ戻る。
        #expect(editor.tabs == [first, second, remoteFile] && !editor.isShowingDiff(remoteFile))

        for tab in editor.tabs { editor.close(tab) }
    }

    // DIFF-F-003：通常表示で未保存編集がある状態で差分表示へ切り替えて通常表示へ戻しても、同じ編集ドキュメントと未保存内容を保持する。
    // DIFF-F-004：通常表示でMarkdownプレビューを開いた状態で差分表示へ切り替えて通常表示へ戻しても、Markdownプレビューの表示状態を保持する。
    // DIFF-F-005：一時タブで差分表示と通常表示を切り替えても、一時タブのまま維持され確定タブへ昇格しない。
    @Test func preservesTabStateAcrossDiffToggle() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let noteURL = try writeFile("note.md", content: "# Saved\n", in: directory)
        let tempURL = try writeFile("temp.swift", content: "let temp = true\n", in: directory)
        let note = FileLocation.local(noteURL)
        let temp = FileLocation.local(tempURL)
        let (files, connections, servers) = makeStores()
        let editor = files.activeEditor

        files.openMarkdownPreview(note, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[note]?.isLoading == false }
        let document = try #require(editor.file(for: note))
        document.content = .text("# Unsaved\n")

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        #expect(editor.tabs == [note] && editor.isShowingDiff(note))
        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-003・004 基準：往復後も同一ドキュメント・未保存内容・Markdownプレビュー状態を保持する。
        #expect(editor.file(for: note) === document && document.hasUnsavedChanges)
        if case let .text(source) = document.content { #expect(source == "# Unsaved\n") }
        else { Issue.record("未保存のテキスト内容が失われました") }
        #expect(editor.markdownPreviews.contains(note))

        files.openTemporaryTab(temp, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[temp]?.isLoading == false }
        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        // DIFF-F-005 基準：一時タブは差分表示中も通常復帰後も一時タブのまま維持される。
        #expect(editor.isShowingDiff(temp) && editor.temporaryTab == temp)
        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        #expect(!editor.isShowingDiff(temp) && editor.temporaryTab == temp)

        editor.close(temp)
        editor.close(note, choice: .discard)
        try await waitForEditorTest { editor.tabs.isEmpty }
    }

    // DIFF-F-006：通常表示で開いているファイルに対して差分を開く操作を行っても別タブを作らず、既存タブを選択して差分表示へ切り替える。
    // DIFF-F-007：差分表示中のファイルに対して通常オープン操作を行うと、既存タブを選択して通常表示へ戻す。
    // DIFF-F-008：未開のファイルを差分表示で開くと、ファイル本文を読み込まずに1枚のタブを差分表示で開き、通常表示へ切り替えたタイミングで本文を読み込む。
    @Test func switchesDisplayModeByEntryPointAndLazyLoadsFile() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let openedURL = try writeFile("opened.swift", content: "opened\n", in: directory)
        let unopenedURL = try writeFile("unopened.swift", content: "unopened\n", in: directory)
        let opened = FileLocation.local(openedURL)
        let unopened = FileLocation.local(unopenedURL)
        let (files, connections, servers) = makeStores()
        let editor = files.activeEditor

        files.open(opened, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[opened]?.isLoading == false }

        files.openDiff(opened)
        // DIFF-F-006 基準：既存通常タブに対して差分オープンしても分裂せず差分表示へ切り替わる。
        #expect(editor.tabs == [opened] && editor.selectedTab == opened && editor.isShowingDiff(opened))

        files.open(opened, hosts: [], connections: connections, servers: servers)
        // DIFF-F-007 基準：差分表示中のタブへ通常オープンすると既存タブのまま通常表示へ戻り差分監視を解放する。
        #expect(editor.tabs == [opened] && !editor.isShowingDiff(opened))
        #expect(editor.local.diffStores[openedURL.standardizedFileURL] == nil)

        files.openDiff(unopened, temporary: true)
        // DIFF-F-008 基準：未開ファイルを差分表示で開いた時点では本文を読み込まない。
        #expect(editor.tabs == [opened, unopened] && editor.isShowingDiff(unopened))
        #expect(editor.local.fileStores[unopened] == nil)

        files.toggleDiff(hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[unopened]?.isLoading == false }
        // DIFF-F-008 基準：通常表示へ切り替えたタイミングで初めて本文を読み込む。
        #expect(!editor.isShowingDiff(unopened))
        #expect(editor.file(for: unopened)?.savedSource == "unopened\n")

        for tab in editor.tabs { editor.close(tab) }
    }

    // DIFF-F-009：未保存編集のあるファイルが差分表示中のときにタブを閉じようとすると保存確認を必要とし、ファイル操作もブロックする。
    @Test func protectsUnsavedChangesWhileShowingDiff() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try writeFile("dirty.swift", content: "saved\n", in: directory)
        let location = FileLocation.local(url)
        let (files, connections, servers) = makeStores()
        let editor = files.activeEditor

        files.open(location, hosts: [], connections: connections, servers: servers)
        try await waitForEditorTest { editor.local.fileStores[location]?.isLoading == false }
        try #require(editor.file(for: location)).content = .text("unsaved\n")
        files.toggleDiff(hosts: [], connections: connections, servers: servers)

        // DIFF-F-009 基準：差分表示中でも未保存編集のあるファイル操作をブロックする。
        #expect(throws: FilesStore.OperationError.self) { try files.rename(url, to: "renamed.swift") }

        editor.close(location, choice: .cancel)
        try await Task.sleep(for: .milliseconds(50))
        // DIFF-F-009 基準：閉じる確認のキャンセルでタブ・未保存編集・差分表示が維持される。
        #expect(editor.tabs == [location] && editor.isShowingDiff(location))
        #expect(editor.file(for: location)?.hasUnsavedChanges == true)

        editor.close(location, choice: .discard)
        try await waitForEditorTest { editor.tabs.isEmpty }
        // DIFF-F-009 基準：破棄を選んで閉じると本文ストア・差分ストアの両方が解放される。
        #expect(editor.local.fileStores[location] == nil)
        #expect(editor.local.diffStores[url.standardizedFileURL] == nil)
    }

    private func makeStores() -> (FilesStore, RemoteConnectionStore, RemoteServerStore) {
        let connections = RemoteConnectionStore()
        return (FilesStore(), connections, RemoteServerStore(connections: connections))
    }

    private func makeTempDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/EditorDiffToggleTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func writeFile(_ name: String, content: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func makeRemoteRoot() throws -> FileLocation {
        let container = try explorerTestModelContainer()
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "server", basePath: "/repo", hostname: "unused", user: "test", identityFile: "")
        return .remote(hostID: host.persistentModelID, path: "/repo")
    }
}

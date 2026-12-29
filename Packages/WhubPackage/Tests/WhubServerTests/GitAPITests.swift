import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
import WhubAgent
import struct WhubClient.WhubClient
import enum WhubClient.WhubClientError
@testable import WhubServer
#if os(Linux)
import Glibc
#else
import Darwin
#endif

// # リモート Git 差分取得
//
// WhubServer は WhubGit を利用し、HEAD と保存済み作業ツリーを比較する。
//
// ## GITWATCH-F-005：Gitの無視対象を監視から除外する
// - Gitのignore設定で無視され、追跡済みファイルを含まないディレクトリは監視しない。
// - Gitの管理ディレクトリ直下のobjectsを除き、管理情報とindexまたはHEADにあるファイルの監視を維持する。
// - 対応テスト：GitAPITests.ignoresUntrackedDirectoriesButWatchesTrackedFiles()、GitAPITests.batchesIgnoreRules()
@Suite struct GitAPITests {
    @Test func clientReportsWatchFailure() async throws {
        let router = Router<BasicRequestContext>()
        router.post("git/watches") { _, _ in
            return Response(status: .serviceUnavailable,
                            body: .init(byteBuffer: .init(string: "{\"error\":{\"code\":\"watch_limit_reached\",\"message\":\"limit\"}}")))
        }
        try await Application(router: router).test(.live) { transport in
            let port = try #require(transport.port)
            let client = try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))
            await #expect(throws: WhubClientError.api(status: 503, code: "watch_limit_reached", message: "limit")) {
                try await client.git.watch(root: "/repo")
            }
        }
    }

    @Test func clientContinuesWaitingForChanges() async throws {
        let state = GitClientWatchTestState()
        let id = UUID()
        let router = Router<BasicRequestContext>()
        router.post("git/watches") { _, _ in
            let body = "{\"id\":\"\(id.uuidString)\",\"revision\":0}"
            return Response(status: .ok, body: .init(byteBuffer: .init(string: body)))
        }
        router.get("git/watches/:id") { _, _ in
            let count = await state.waited()
            if count == 1 { return Response(status: .noContent) }
            if count == 2 { return Response(status: .ok, body: .init(byteBuffer: .init(string: "{\"revision\":1}"))) }
            try await state.waitForStop()
            return Response(status: .noContent)
        }
        router.delete("git/watches/:id") { _, _ in
            await state.stopped()
            return Response(status: .noContent)
        }
        let app = Application(router: router)
        try await app.test(.live) { transport in
            let port = try #require(transport.port)
            let client = try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))
            let watch = try await client.git.watch(root: "/repo")
            #expect(watch.initialRevision == 0)
            var iterator = watch.updates.makeAsyncIterator()
            #expect(try await iterator.next() == 1)
            await watch.stop()
            #expect(await state.waitCount >= 2)
            #expect(await state.stopCount == 1)
        }
    }

    @Test func clientReadsChangesAndDiff() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try fixture.write("a + 日本語.txt", "before")
        try fixture.git(["add", "."])
        try fixture.git(["commit", "-q", "-m", "initial"])
        try fixture.write("a + 日本語.txt", "after")
        try await fixture.app.test(.live) { transport in
            let port = try #require(transport.port)
            let client = try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))
            let changes = try await client.git.changes(root: fixture.root.path)
            #expect(changes.count == 1)
            #expect(changes.first?.path == "a + 日本語.txt")
            #expect(changes.first?.change == "modified")
            let diff = try await client.git.diff(root: fixture.root.path, path: "a + 日本語.txt")
            #expect(diff.content.before == "before")
            #expect(diff.content.after == "after")
            await #expect(throws: WhubClientError.invalidPath) {
                try await client.git.diff(root: fixture.root.path, path: "../outside")
            }
        }
    }

    #if os(Linux)
    @Test func clientReceivesWatchUpdates() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try await fixture.app.test(.live) { transport in
            let port = try #require(transport.port)
            let client = try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))
            let watch = try await client.git.watch(root: fixture.root.path)
            let writer = Task {
                try await Task.sleep(for: .seconds(6))
                try fixture.write("watched.txt", "changed")
            }
            var iterator = watch.updates.makeAsyncIterator()
            let revision = try await iterator.next()
            try await writer.value
            #expect(try #require(revision) > watch.initialRevision)
            await watch.stop()
            #expect(try await iterator.next() == nil)
        }
    }

    // ## GITWATCH-F-007：監視エラーを通知する
    // - inotifyの監視登録がENOSPCで失敗した場合は、開始時・監視中とも503と`watch_limit_reached`を返す。
    // - その他の監視失敗は503と`watch_failed`、期限切れの監視IDは410と`watch_expired`を返す。
    // - 応答本文は共通の`error.code`と`error.message`を持つJSONとする。
    // - 対応テスト：GitAPITests.reportsWatchErrors()
    @Test func reportsWatchErrors() async throws {
        let limit = LinuxFileWatcher.SystemError(operation: "inotify_add_watch", code: ENOSPC)
        let failure = LinuxFileWatcher.SystemError(operation: "poll", code: EIO)
        for (store, expected) in [
            (LinuxGitWatchStore(makeWatcher: { _, _, _ in throw limit }), "watch_limit_reached"),
            (LinuxGitWatchStore(makeWatcher: { _, _, _ in throw failure }), "watch_failed"),
        ] {
            let fixture = try await GitFixture(git: GitAPI(watches: store))
            defer { fixture.remove() }
            try await fixture.app.test(.router) { client in
                let response = try await client.execute(uri: fixture.uri("watches"), method: .post)
                #expect(response.status == .serviceUnavailable)
                let body = try JSONDecoder().decode([String: [String: String]].self, from: Data(response.body.readableBytesView))
                #expect(body["error"]?["code"] == expected)
                #expect(body["error"]?["message"]?.isEmpty == false)
            }
        }

        let store = LinuxGitWatchStore(nextEvent: { _ in throw limit })
        let fixture = try await GitFixture(git: GitAPI(watches: store))
        defer { fixture.remove() }
        try await fixture.app.test(.router) { client in
            let start = try await client.execute(uri: fixture.uri("watches"), method: .post)
            #expect(start.status == .ok)
            let watch = try JSONDecoder().decode(WatchResponse.self, from: Data(start.body.readableBytesView))
            let failed = try await client.execute(uri: "/git/watches/\(watch.id)?after=0", method: .get)
            #expect(failed.status == .serviceUnavailable)
            let body = try JSONDecoder().decode([String: [String: String]].self, from: Data(failed.body.readableBytesView))
            #expect(body["error"]?["code"] == "watch_limit_reached")
            _ = try await client.execute(uri: "/git/watches/\(watch.id)", method: .delete)
            let expired = try await client.execute(uri: "/git/watches/\(watch.id)?after=0", method: .get)
            #expect(expired.status == .gone)
            let expiredBody = try JSONDecoder().decode([String: [String: String]].self, from: Data(expired.body.readableBytesView))
            #expect(expiredBody["error"]?["code"] == "watch_expired")
        }
        await store.shutdown()
    }

    @Test func ignoresUntrackedDirectoriesButWatchesTrackedFiles() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("ignored/nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("tracked"), withIntermediateDirectories: true)
        try fixture.write(".gitignore", "ignored/\ntracked/\n")
        try fixture.write("ignored/nested/file", "ignored")
        try fixture.write("tracked/file", "tracked")
        try fixture.git(["add", "-f", "tracked/file"])
        let git = fixture.root.appendingPathComponent(".git")
        let watcher = try LinuxFileWatcher(roots: [fixture.root, git], worktree: fixture.root, managementDirectories: [git])
        try fixture.write("ignored/nested/file", "modified")
        #expect(try watcher.nextEvent(timeoutMilliseconds: 150) == nil)
        try fixture.write("tracked/file", "modified")
        #expect(try watcher.nextEvent(timeoutMilliseconds: 2_000) == .changed)
    }

    // GITWATCH-F-008：コミット後も同じ監視IDで次の編集が通知される。
    // 未検証：Mac側で更新中もExplorerのファイル一覧が表示され続けること。
    @Test func watchSurvivesCommitsAndReportsNextEdit() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try fixture.write("tracked.txt", "before")
        try fixture.git(["add", "tracked.txt"])
        let store = LinuxGitWatchStore()
        let watch = try await store.start(root: fixture.root.path)
        do {
            var revision = watch.revision
            // Gitの一時ファイルが走査中に消える状況を起こしやすくする。
            for index in 0..<8 {
                try fixture.git(["commit", "--allow-empty", "-q", "-m", "commit \(index)"])
                let next = try await store.wait(id: watch.id, after: revision, timeout: .seconds(3))
                // GITWATCH-F-008 基準：各コミット後、同じ監視IDで3秒以内に変更通知を受け取れる。
                revision = try #require(next)
            }
            // コミットに伴う後続通知を次の編集の通知と取り違えないようにする。
            let deadline = ContinuousClock.now + .seconds(3)
            while let next = try await store.wait(id: watch.id, after: revision, timeout: .milliseconds(100)) {
                try #require(ContinuousClock.now < deadline, "コミット後の通知が3秒以内に収束しませんでした")
                revision = next
            }
            try fixture.write("tracked.txt", "after")
            let edit = try await store.wait(id: watch.id, after: revision, timeout: .seconds(3))
            // GITWATCH-F-008 基準：コミット後のファイル編集も同じ監視IDで3秒以内に通知される。
            #expect(edit != nil)
        } catch {
            await store.shutdown()
            throw error
        }
        await store.shutdown()
    }

    // GITWATCH-F-009：Git内部のオブジェクト生成は通知せず、作業ツリーの同名フォルダの編集は通知する。
    @Test func ignoresOnlyGitObjectStorage() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("objects"), withIntermediateDirectories: false)
        try fixture.write("objects/file", "before")
        let git = fixture.root.appendingPathComponent(".git")
        let watcher = try LinuxFileWatcher(roots: [fixture.root, git], worktree: fixture.root, managementDirectories: [git])

        try fixture.git(["hash-object", "-w", "objects/file"])
        // GITWATCH-F-009 基準：Gitのオブジェクトを保存しただけでは変更通知が届かない。
        try #require(try watcher.nextEvent(timeoutMilliseconds: 150) == nil)
        try fixture.write("objects/file", "after")
        // GITWATCH-F-009 基準：作業ツリーのobjects内の編集は2秒以内に通知される。
        #expect(try watcher.nextEvent(timeoutMilliseconds: 2_000) == .changed)
    }

    // GITWATCH-F-010：監視登録前に子ディレクトリが消えても、後続の編集が通知される。
    @Test func keepsWatchingAfterNewDirectoryDisappears() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        let watcher = try LinuxFileWatcher(roots: [fixture.root])
        let child = fixture.root.appendingPathComponent("transient", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: child)
        // GITWATCH-F-010 基準：作成と削除をまとめて処理しても、エラーにならず変更が通知される。
        _ = try #require(try watcher.nextEvent(timeoutMilliseconds: 2_000))
        try fixture.write("next.txt", "after")
        // GITWATCH-F-010 基準：同じ監視で次のファイル作成が2秒以内に通知される。
        #expect(try watcher.nextEvent(timeoutMilliseconds: 2_000) == .changed)
    }

    @Test func batchesIgnoreRules() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        let names = (0..<80).map { "folder-\($0)-" + String(repeating: "日本語", count: 8) + " space\nline" }
        for name in names {
            try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent(name), withIntermediateDirectories: true)
            try fixture.write(name + "/file", "before")
        }
        try fixture.write(".gitignore", "/folder-*/\n!/folder-1-*/\n!/folder-79-*/\n")
        let git = fixture.root.appendingPathComponent(".git")
        let watcher = try LinuxFileWatcher(roots: [fixture.root, git], worktree: fixture.root, managementDirectories: [git])
        for index in names.indices where index != 1 && index != 79 {
            try fixture.write(names[index] + "/file", "ignored")
        }
        #expect(try watcher.nextEvent(timeoutMilliseconds: 150) == nil)
        for index in [1, 79] {
            try fixture.write(names[index] + "/file", "included")
            #expect(try watcher.nextEvent(timeoutMilliseconds: 2_000) == .changed)
            while try watcher.nextEvent(timeoutMilliseconds: 0) != nil {}
        }
    }

    // ## GITWATCH-F-006：ignore設定の変更を反映する
    // - `.gitignore`、Gitのindex、HEAD、設定、info/excludeの変更時に監視を再構築する。
    // - 対応テスト：GitAPITests.rechecksIgnoreRules()
    @Test func rechecksIgnoreRules() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("ignored"), withIntermediateDirectories: true)
        try fixture.write(".gitignore", "ignored/\n")
        try fixture.write("ignored/file", "before")
        let store = LinuxGitWatchStore()
        let watch = try await store.start(root: fixture.root.path)
        try fixture.write(".gitignore", "")
        let updated = try await store.wait(id: watch.id, after: watch.revision, timeout: .seconds(3))
        #expect(updated != nil)
        try fixture.write("ignored/file", "after")
        let changed = try await store.wait(id: watch.id, after: try #require(updated), timeout: .seconds(3))
        #expect(changed != nil)
        await store.shutdown()
    }

    // ## GITWATCH-F-004：HTTPで変更を待機し監視を解除する
    // - POST `/git/watches?root=<absolute path>` は監視IDと更新番号を返す。
    // - GET `/git/watches/<id>?after=<revision>` は更新番号が進むと番号を返し、5秒間変更がなければ204を返す。
    // - DELETE `/git/watches/<id>` は購読を解除する。存在しない監視IDは410を返す。
    // - 同じrootの購読は監視を共有する。60秒間利用されない購読は期限切れとなる。
    // - 対応テスト：GitAPITests.notifiesAndReleasesWatch()
    @Test func notifiesAndReleasesWatch() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try await fixture.app.test(.router) { client in
            let start = try await client.execute(uri: fixture.uri("watches"), method: .post)
            #expect(start.status == .ok)
            let watch = try JSONDecoder().decode(WatchResponse.self, from: Data(start.body.readableBytesView))
            let unchanged = try await client.execute(uri: "/git/watches/\(watch.id)?after=\(watch.revision)", method: .get)
            #expect(unchanged.status == .noContent)
            let writer = Task {
                try await Task.sleep(for: .milliseconds(200))
                try fixture.write("watched.txt", "changed")
            }
            let changed = try await client.execute(uri: "/git/watches/\(watch.id)?after=\(watch.revision)", method: .get)
            try await writer.value
            #expect(changed.status == .ok)
            let update = try JSONDecoder().decode(WatchUpdate.self, from: Data(changed.body.readableBytesView))
            #expect(update.revision > watch.revision)
            let stop = try await client.execute(uri: "/git/watches/\(watch.id)", method: .delete)
            #expect(stop.status == .noContent)
            let expired = try await client.execute(uri: "/git/watches/\(watch.id)?after=0", method: .get)
            #expect(expired.status == .gone)
        }
    }
    #endif
    // ## GITAPI-F-001：変更ファイル一覧を取得する
    // - 前提：Git リポジトリに保存済みの変更ファイルと未追跡ファイルがある
    // - 操作：変更ファイル一覧を要求する
    // - 期待結果：変更ファイルの相対パスと変更種別が返り、保存済みの内容が HEAD と同じファイルは含まれない
    // - 対応テスト：GitAPITests.listsSavedChangesAgainstHEAD()
    @Test func listsSavedChangesAgainstHEAD() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try fixture.write("changed.txt", "before")
        try fixture.write("restored.txt", "before")
        try fixture.git(["add", "."])
        try fixture.git(["commit", "-q", "-m", "initial"])
        try fixture.write("changed.txt", "after")
        try fixture.write("restored.txt", "staged")
        try fixture.git(["add", "restored.txt"])
        try fixture.write("restored.txt", "before")
        try fixture.write("new + 日本語.txt", "new")

        try await fixture.app.test(.router) { client in
            let response = try await client.execute(uri: fixture.uri("changes"), method: .get)
            #expect(response.status == .ok)
            let result = try JSONDecoder().decode([[String: String]].self, from: Data(response.body.readableBytesView))
            #expect(result == [["path": "changed.txt", "change": "modified"],
                               ["path": "new + 日本語.txt", "change": "added"]])
        }
    }

    // ## GITAPI-F-002：ファイルの変更前後を取得する
    // - 前提：HEAD から内容が変更または削除されたテキストファイルがある
    // - 操作：ファイルの差分を要求する
    // - 期待結果：変更種別と HEAD の内容、保存済みの内容が返る。削除後の内容は空文字になる
    // - 対応テスト：GitAPITests.returnsBeforeAndAfterForChangedAndDeletedFiles()
    @Test func returnsBeforeAndAfterForChangedAndDeletedFiles() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try fixture.write("changed.txt", "before")
        try fixture.write("deleted.txt", "removed")
        try fixture.git(["add", "."])
        try fixture.git(["commit", "-q", "-m", "initial"])
        try fixture.write("changed.txt", "after")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("deleted.txt"))

        try await fixture.app.test(.router) { client in
            for (path, change, before, after) in [("changed.txt", "modified", "before", "after"),
                                                   ("deleted.txt", "deleted", "removed", "")] {
                let response = try await client.execute(uri: fixture.uri("diff", path: path), method: .get)
                #expect(response.status == .ok)
                let result = try JSONDecoder().decode(DiffResponse.self, from: Data(response.body.readableBytesView))
                #expect(result.path == path)
                #expect(result.change == change)
                #expect(result.content.type == "text")
                #expect(result.content.before == before)
                #expect(result.content.after == after)
            }
        }
    }

    // ## GITAPI-F-003：非対応のファイル形式を通知する
    // - 前提：未追跡のバイナリファイルがある
    // - 操作：ファイルの差分を要求する
    // - 期待結果：変更種別とバイナリが非対応である理由が返る
    // - 対応テスト：GitAPITests.reportsUnsupportedBinaryContent()
    @Test func reportsUnsupportedBinaryContent() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        try Data([0, 1, 2]).write(to: fixture.root.appendingPathComponent("binary"))

        try await fixture.app.test(.router) { client in
            let response = try await client.execute(uri: fixture.uri("diff", path: "binary"), method: .get)
            #expect(response.status == .ok)
            let result = try JSONDecoder().decode(DiffResponse.self, from: Data(response.body.readableBytesView))
            #expect(result.change == "added")
            #expect(result.content.type == "unsupported")
            #expect(result.content.reason == "binary")
        }
    }

    // ## GITAPI-F-004：不正なパスを拒否する
    // - 前提：相対パスがルート外を指す、または要求のパスが不正である
    // - 操作：変更一覧またはファイル差分を要求する
    // - 期待結果：要求は不正なリクエストとして拒否される
    // - 対応テスト：GitAPITests.rejectsInvalidPaths()
    @Test func rejectsInvalidPaths() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }

        try await fixture.app.test(.router) { client in
            for uri in [fixture.uri("diff", path: "../outside"), fixture.uri("diff", path: "/absolute"),
                        fixture.uri("diff"), fixture.uri("changes") + "&root=/", "/git/changes?root=relative"] {
                let response = try await client.execute(uri: uri, method: .get)
                #expect(response.status == .badRequest)
            }
        }
    }

    // ## GITAPI-F-005：リポジトリ以外のルートを通知する
    // - 前提：指定したディレクトリが Git リポジトリ内にない
    // - 操作：変更ファイル一覧を要求する
    // - 期待結果：リポジトリでないことを示すエラーが返る
    // - 対応テスト：GitAPITests.reportsNonRepository()
    @Test func reportsNonRepository() async throws {
        let fixture = try await GitFixture()
        defer { fixture.remove() }
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw GitFixtureError.invalidTemporaryDirectory
        }
        defer { free(resolved) }
        let nonRepository = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("whub-git-api-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: nonRepository, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: nonRepository) }

        try await fixture.app.test(.router) { client in
            let response = try await client.execute(uri: fixture.uri("changes", root: nonRepository), method: .get)
            #expect(response.status == .unprocessableContent)
            let body = try JSONDecoder().decode([String: [String: String]].self, from: Data(response.body.readableBytesView))
            #expect(body["error"]?["code"] == "not_repository")
        }
    }
}

private actor GitClientWatchTestState {
    private(set) var waitCount = 0
    private(set) var stopCount = 0
    func waited() -> Int { waitCount += 1; return waitCount }
    func stopped() { stopCount += 1 }

    func waitForStop() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while stopCount == 0 {
            guard ContinuousClock.now < deadline else { throw GitFixtureError.watchDidNotStop }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

#if os(Linux)
private struct WatchResponse: Decodable { let id: UUID; let revision: UInt64 }
private struct WatchUpdate: Decodable { let revision: UInt64 }
#endif

private struct DiffResponse: Decodable {
    struct Content: Decodable {
        let type: String
        let before: String?
        let after: String?
        let reason: String?
    }
    let path: String
    let change: String?
    let content: Content
}

private final class GitFixture: Sendable {
    let root: URL
    let app: Application<RouterResponder<BasicRequestContext>>

    init(git: GitAPI = GitAPI()) async throws {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw GitFixtureError.invalidTemporaryDirectory
        }
        defer { free(resolved) }
        root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("whub-git-api-\(UUID().uuidString)/repo")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configuration = ManagerConfiguration(environment: .dev, source: root, swift: "/usr/bin/swift",
                                                 service: "fixture", healthURL: URL(string: "http://127.0.0.1/ping")!)
        let manager = ManagerAPI(manager: ServerManager(root: root), configuration: configuration,
                                 executable: root, running: nil)
        app = Application(router: makeRouter(files: FilesAPI(), manager: manager, agent: AgentAPI(runtime: await AgentRuntime()), git: git))
        do { try self.git(["init", "-q", "-b", "main"]) }
        catch { remove(); throw error }
    }

    func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }

    func git(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                             "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GitFixtureError.commandFailed(process.terminationStatus) }
    }

    func uri(_ endpoint: String, root: URL? = nil, path: String? = nil) -> String {
        var components = URLComponents()
        components.path = "/git/\(endpoint)"
        components.queryItems = [URLQueryItem(name: "root", value: (root ?? self.root).path)]
        if let path { components.queryItems!.append(URLQueryItem(name: "path", value: path)) }
        return components.string!.replacingOccurrences(of: "+", with: "%2B")
    }

    func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
}

private enum GitFixtureError: Error {
    case watchDidNotStop
    case invalidTemporaryDirectory, commandFailed(Int32)
}

import Foundation
import SwiftData
import Synchronization
import Testing
import WhubClient
@testable import WhubAgent
@testable import WhubCore
@testable import whub

@Suite @MainActor
struct AgentStoreRecoveryTests {
    // AGENTBOOK-F-002：リモート再接続時に旧セッションが404でも、会話済みタブは新しいセッションを作成して会話履歴を自動再開し、以降の送信・更新も継続できる。
    @Test func recoversConversationAfterRemoteServerRestartAndContinuesSending() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        let initialAdapter = try #require(fixture.server.adapters.last)
        initialAdapter.sendAction = { _ in
            initialAdapter.emit(.conversationIDChanged("conv-1"))
            initialAdapter.emit(.output(.message(.init(id: "a1", role: .answer, title: "Answer",
                                                       content: .markdown("First answer"), status: .completed))))
            initialAdapter.emit(.completed)
        }
        await store.send([.text("First question")])
        try #require(await testEventually { store.conversationID == "conv-1" && !store.isBusy })

        fixture.server.restart {
            let adapter = TestAgentSession()
            adapter.resumeAction = { entry in
                var exchange = WhubAgent.AgentExchange(input: [.text("First question")])
                exchange.outputs = [.message(.init(id: "a1", role: .answer, title: "Answer",
                                                   content: .markdown("First answer"), status: .completed))]
                exchange.status = .completed
                return AgentHistorySnapshot(entry: entry, exchanges: [exchange], selectedModelOption: nil)
            }
            adapter.sendAction = { _ in
                adapter.emit(.output(.message(.init(id: "a2", role: .answer, title: "Answer",
                                                   content: .markdown("Second answer"), status: .completed))))
                adapter.emit(.completed)
            }
            return adapter
        }
        await store.connect(directory: "/workspace", reconnect: true)

        // AGENTBOOK-F-002 基準：404エラーを残さず再接続し、同じ会話履歴を保持したまま続行送信の回答も反映される。
        #expect(store.isConnected)
        #expect(store.errorMessage == nil)
        #expect(store.conversationID == "conv-1")
        #expect(store.exchanges.count == 1)

        await store.send([.text("Follow up")])
        try #require(await testEventually { store.exchanges.count == 2 && !store.isBusy })
        #expect(store.exchanges.last?.answers.first?.agentBookText == "Second answer")
    }

    // AGENTBOOK-F-003：リモート再接続時に旧セッションが404でも、リモートに同じ会話の別セッションが稼働中ならそれを再利用して再接続する。
    @Test func reusesLiveRemoteSessionForSameConversationOnNotFound() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        let initialAdapter = try #require(fixture.server.adapters.last)
        initialAdapter.sendAction = { _ in
            initialAdapter.emit(.conversationIDChanged("conv-shared"))
            initialAdapter.emit(.completed)
        }
        await store.send([.text("Hello")])
        try #require(await testEventually { store.conversationID == "conv-shared" && !store.isBusy })

        var resumeCalls = 0
        fixture.server.restart {
            let adapter = TestAgentSession()
            adapter.resumeAction = { entry in
                resumeCalls += 1
                return AgentHistorySnapshot(entry: entry, exchanges: [testRemoteExchange("Resumed")], selectedModelOption: nil)
            }
            return adapter
        }
        let replacement = try await fixture.server.runtime.create(kind: .codex, directory: "/workspace")
        let replacementAdapter = try #require(fixture.server.adapters.last)
        replacementAdapter.sendAction = { _ in
            replacementAdapter.emit(.conversationIDChanged("conv-shared"))
            replacementAdapter.emit(.output(.message(.init(id: "live", role: .answer, title: "Answer",
                                                           content: .markdown("Live output"), status: .completed))))
            replacementAdapter.emit(.completed)
        }
        _ = try fixture.server.runtime.execute(sessionID: replacement.id,
                                               command: AgentCommand(action: .send([.text("Live prompt")])))
        try #require(await testEventually {
            (try? fixture.server.runtime.state(sessionID: replacement.id).conversationID) == "conv-shared"
        })

        await store.connect(directory: "/workspace", reconnect: true)

        // AGENTBOOK-F-003 基準：新規作成やresumeを行わず、同じ会話IDを持つ稼働中セッションの状態へ切り替わる。
        #expect(store.isConnected)
        #expect(store.errorMessage == nil)
        #expect(resumeCalls == 0)
        #expect(fixture.server.runtime.list().count == 1)
        #expect(store.exchanges.first?.answers.first?.agentBookText == "Live output")
    }

    // AGENTBOOK-F-004：リモート再接続時に旧セッションが404でも、空のタブは新しい空セッションを作り直して再接続できる。
    @Test func recreatesEmptyRemoteSessionOnNotFound() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        try #require(store.isConnected && store.exchanges.isEmpty)

        fixture.server.restart {
            let adapter = TestAgentSession()
            adapter.sendAction = { _ in
                adapter.emit(.output(.message(.init(id: "new", role: .answer, title: "Answer",
                                                   content: .markdown("Fresh answer"), status: .completed))))
                adapter.emit(.completed)
            }
            return adapter
        }
        await store.connect(directory: "/workspace", reconnect: true)

        // AGENTBOOK-F-004 基準：空タブは404後に新セッションへ再接続でき、そのまま送信して回答を受け取れる。
        #expect(store.isConnected)
        #expect(store.errorMessage == nil)
        await store.send([.text("New question")])
        try #require(await testEventually { store.exchanges.count == 1 && !store.isBusy })
        #expect(store.exchanges.first?.answers.first?.agentBookText == "Fresh answer")
    }

    // AGENTBOOK-F-005：リモート再接続時に旧セッションが404でも、初回送信途中で会話ID未確定のタブは既存表示を上書きせずエラーを表示する。
    @Test func preservesUnsavedInitialExchangeWhenConversationIDIsMissingOnNotFound() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        await store.send([.text("Unsaved prompt")])
        try #require(await testEventually { store.exchanges.count == 1 && store.conversationID == nil })

        fixture.server.restart()
        await store.connect(directory: "/workspace", reconnect: true)
        await store.connect(directory: "/workspace")

        // AGENTBOOK-F-005 基準：会話ID未確定の既存表示を空セッションで消さず、未接続と404エラーを保持する。
        #expect(!store.isConnected)
        #expect(store.errorMessage == "セッションが存在しません。")
        #expect(store.exchanges.count == 1)
        #expect(store.exchanges.first?.input == [.text("Unsaved prompt")])
        #expect(fixture.server.runtime.list().isEmpty)
    }

    // AGENTBOOK-F-006：リモート404からの自動再開が失敗した場合、元の会話表示を壊さずエラーを表示し、次回再接続で再試行できる。
    @Test func preservesConversationWhenRecoveryResumeFailsAndRetriesOnNextConnect() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        let initialAdapter = try #require(fixture.server.adapters.last)
        initialAdapter.sendAction = { _ in
            initialAdapter.emit(.conversationIDChanged("conv-retry"))
            initialAdapter.emit(.output(.message(.init(id: "orig", role: .answer, title: "Answer",
                                                       content: .markdown("Original answer"), status: .completed))))
            initialAdapter.emit(.completed)
        }
        await store.send([.text("Original question")])
        try #require(await testEventually { store.conversationID == "conv-retry" && !store.isBusy })

        var shouldFailResume = true
        fixture.server.restart {
            let adapter = TestAgentSession()
            adapter.resumeAction = { entry in
                if shouldFailResume { throw AgentError(.adapterFailed, "一時的な再開失敗") }
                var exchange = WhubAgent.AgentExchange(input: [.text("Original question")])
                exchange.outputs = [.message(.init(id: "orig", role: .answer, title: "Answer",
                                                   content: .markdown("Original answer"), status: .completed))]
                exchange.status = .completed
                return AgentHistorySnapshot(entry: entry, exchanges: [exchange], selectedModelOption: nil)
            }
            return adapter
        }

        await store.connect(directory: "/workspace", reconnect: true)

        // AGENTBOOK-F-006 基準：resume失敗時はエラーを表示しつつ元の会話表示と会話IDを維持する。
        #expect(!store.isConnected)
        #expect(store.errorMessage == "一時的な再開失敗")
        #expect(store.conversationID == "conv-retry")
        #expect(store.exchanges.count == 1)
        #expect(store.exchanges.first?.answers.first?.agentBookText == "Original answer")

        shouldFailResume = false
        await store.connect(directory: "/workspace")

        // AGENTBOOK-F-006 基準：次回の再接続で自動再開を再試行し、接続と会話表示を復旧できる。
        #expect(store.isConnected)
        #expect(store.errorMessage == nil)
        #expect(store.conversationID == "conv-retry")
        #expect(store.exchanges.count == 1)
    }
}

private func testRemoteExchange(_ text: String) -> WhubAgent.AgentExchange {
    var exchange = WhubAgent.AgentExchange(input: [.text(text)])
    exchange.outputs = [.message(.init(id: "a", role: .answer, title: "Answer",
                                       content: .markdown("Answer"), status: .completed))]
    exchange.status = .completed
    return exchange
}

@MainActor
private final class RemoteAgentFixture {
    let container: ModelContainer
    let host: RemoteHost
    let connections: RemoteConnectionStore
    let servers: RemoteServerStore
    let session: URLSession
    let server: RemoteAgentTestServer
    let token: String

    var target: AgentExecutionTarget { .remote(host: host, servers: servers) }

    init(makeAdapter: @escaping @MainActor () -> TestAgentSession = { TestAgentSession() }) async throws {
        token = UUID().uuidString
        server = RemoteAgentTestServer(makeAdapter: makeAdapter)
        RemoteAgentTestProtocol.register(server, for: token)
        container = try ModelContainer(for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container.mainContext.autosaveEnabled = false
        let baseURL = "http://remote.test:8081/\(token)/"
        host = try HostStore(context: container.mainContext).addRemote(
            name: "fixture", basePath: "/workspace", hostname: "unused", user: "test", identityFile: "",
            devServerURL: baseURL, prodServerURL: baseURL
        )
        connections = RemoteConnectionStore { host in
            let process = try SSH.Connection(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
            return SSHConnectionService(
                configuration: try SSH.Configuration(hostname: host.hostname, user: host.user),
                master: process, controlDirectory: try SSHConnectionService.makeControlDirectory()
            )
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RemoteAgentTestProtocol.self]
        session = URLSession(configuration: configuration)
        servers = RemoteServerStore(connections: connections, session: session,
                                    forward: { _, _, _ in 32001 }, cancel: { _, _, _, _ in })
        await connections.connect(host)
    }

    func tearDown() async {
        RemoteAgentTestProtocol.unregister(for: token)
        server.shutdown()
        await servers.close()
        await connections.shutdown()
        session.invalidateAndCancel()
    }
}

@MainActor
private final class RemoteAgentTestServer {
    private(set) var runtime: AgentRuntime
    private(set) var adapters: [TestAgentSession] = []
    private var adapterFactory: @MainActor () -> TestAgentSession

    init(makeAdapter: @escaping @MainActor () -> TestAgentSession) {
        adapterFactory = makeAdapter
        runtime = AgentRuntime()
        runtime = makeRuntime(makeAdapter)
    }

    func restart(makeAdapter: (@MainActor () -> TestAgentSession)? = nil) {
        if let makeAdapter { adapterFactory = makeAdapter }
        runtime.shutdown()
        runtime = makeRuntime(adapterFactory)
    }

    func shutdown() { runtime.shutdown() }

    private func makeRuntime(_ factory: @escaping @MainActor () -> TestAgentSession) -> AgentRuntime {
        AgentRuntime(makeAdapter: { [weak self] _ in
            let adapter = factory()
            self?.adapters.append(adapter)
            return adapter
        })
    }

    func handle(method: String, path: String, query: [String: String], body: Data) async -> (Int, Data) {
        do {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 2, parts[0] == "agent", parts[1] == "sessions" else {
                return encodeError(status: 404, code: "notFound", message: "経路が存在しません。")
            }
            if parts.count == 2 {
                if method == "POST" {
                    let config = try decode(AgentSessionConfiguration.self, from: body)
                    let state = try await runtime.create(kind: config.kind, directory: config.directory)
                    return try (201, encode(runtime.summary(sessionID: state.id)))
                }
                return try (200, encode(runtime.summaries()))
            }
            guard let id = UUID(uuidString: parts[2]) else {
                return encodeError(status: 400, code: "invalid_request", message: "不正なセッションIDです。")
            }
            return try await handleSession(id: id, method: method, tail: Array(parts.dropFirst(3)), query: query, body: body)
        } catch let error as AgentError {
            return encodeError(status: status(for: error), code: error.code.rawValue, message: error.message)
        } catch {
            return encodeError(status: 500, code: "operation_failed", message: error.localizedDescription)
        }
    }

    private func handleSession(id: UUID, method: String, tail: [String],
                               query: [String: String], body: Data) async throws -> (Int, Data) {
        switch (method, tail.count, tail.first) {
        case ("GET", 0, _):
            return try (200, encode(runtime.summary(sessionID: id)))
        case ("DELETE", 0, _):
            try runtime.close(sessionID: id)
            return (204, Data())
        case ("POST", 1, "snapshots"):
            return try (201, encode(runtime.openSnapshot(sessionID: id)))
        case ("GET", 2, "snapshots"), ("DELETE", 2, "snapshots"):
            return try handleSnapshot(id: id, method: method, rawSnapshotID: tail[1], query: query)
        case ("GET", 1, "changes"):
            return try await handleChanges(id: id, query: query)
        case ("POST", 1, "commands"):
            let command = try decode(AgentCommand.self, from: body)
            return try (202, encode(runtime.execute(sessionID: id, command: command)))
        default:
            return encodeError(status: 404, code: "notFound", message: "経路が存在しません。")
        }
    }

    private func handleSnapshot(id: UUID, method: String, rawSnapshotID: String,
                                query: [String: String]) throws -> (Int, Data) {
        guard let snapshotID = UUID(uuidString: rawSnapshotID) else { throw AgentError(.invalidInput, "不正なIDです。") }
        if method == "DELETE" {
            try runtime.releaseSnapshot(sessionID: id, snapshotID: snapshotID)
            return (204, Data())
        }
        let cursor = Int(query["cursor"] ?? "0") ?? 0
        return try (200, encode(runtime.snapshotPage(sessionID: id, snapshotID: snapshotID, cursor: cursor)))
    }

    private func handleChanges(id: UUID, query: [String: String]) async throws -> (Int, Data) {
        guard let rawSnapshot = query["snapshot"], let snapshotID = UUID(uuidString: rawSnapshot),
              let rawAfter = query["after"], let after = UInt64(rawAfter) else {
            throw AgentError(.invalidInput, "不正なクエリです。")
        }
        let cursor = Int(query["cursor"] ?? "0") ?? 0
        if let page = try runtime.changePage(sessionID: id, snapshotID: snapshotID, after: after, cursor: cursor) {
            return try (200, encode(page))
        }
        guard let next = try await waitForChange(sessionID: id, snapshotID: snapshotID, after: after) else {
            return (204, Data())
        }
        return try (200, encode(next))
    }

    private func waitForChange(sessionID: UUID, snapshotID: UUID, after: UInt64) async throws -> AgentTransferPage? {
        try await withThrowingTaskGroup(of: AgentTransferPage?.self) { group in
            group.addTask { @MainActor in
                _ = try await self.runtime.changes(sessionID: sessionID, after: after)
                return try self.runtime.changePage(sessionID: sessionID, snapshotID: snapshotID, after: after)
            }
            group.addTask { @MainActor in
                try await Task.sleep(for: .milliseconds(100))
                return try self.runtime.changePage(sessionID: sessionID, snapshotID: snapshotID, after: after)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private func status(for error: AgentError) -> Int {
        switch error.code {
        case .invalidInput: 400
        case .notFound: 404
        case .conflict: 409
        case .unsupported: 422
        case .closed, .resyncRequired: 410
        case .adapterFailed: 502
        }
    }

    private func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(value)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(type, from: data)
    }

    private func encodeError(status: Int, code: String, message: String) -> (Int, Data) {
        let payload = ["error": ["code": code, "message": message]]
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        return (status, data)
    }
}

private final class RemoteAgentTestProtocol: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: RemoteAgentTestServer]>([:])
    private var requestTask: Task<Void, Never>?

    static func register(_ server: RemoteAgentTestServer, for token: String) {
        servers.withLock { $0[token] = server }
    }

    static func unregister(for token: String) {
        servers.withLock { _ = $0.removeValue(forKey: token) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let token = parts.first,
              let server = Self.servers.withLock({ $0[token] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let subpath = parts.dropFirst().joined(separator: "/")
        let method = request.httpMethod ?? "GET"
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(queryItems.compactMap { item in item.value.map { (item.name, $0) } },
                               uniquingKeysWith: { _, latest in latest })
        let body = readBody(from: request)
        requestTask = Task { [weak self] in
            let (status, data) = await server.handle(method: method, path: subpath, query: query, body: body)
            guard let self, !Task.isCancelled else { return }
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { requestTask?.cancel() }

    private func readBody(from request: URLRequest) -> Data {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return data
    }
}

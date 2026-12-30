import Foundation
import SwiftData
import Synchronization
import WhubClient
@testable import WhubAgent
@testable import WhubCore
@testable import whub

@MainActor
final class RemoteAgentFixture {
    let container: ModelContainer
    let host: RemoteHost
    let connections: RemoteConnectionStore
    let servers: RemoteServerStore
    let session: URLSession
    let server: RemoteAgentTestServer
    private var extraServers: [(token: String, server: RemoteAgentTestServer)] = []
    private let token: String

    var target: AgentExecutionTarget { .remote(host: host, servers: servers) }

    init(basePath: String = "/workspace",
         makeAdapter: @escaping @MainActor () -> TestAgentSession = { TestAgentSession() }) async throws {
        token = UUID().uuidString
        server = RemoteAgentTestServer(makeAdapter: makeAdapter)
        RemoteAgentTestProtocol.register(server, for: token)
        container = try testModelContainer()
        let baseURL = "http://remote.test:8081/\(token)/"
        host = try HostStore(context: container.mainContext).addRemote(
            name: "fixture", basePath: basePath, hostname: "unused", user: "test", identityFile: "",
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

    func addRemoteHost(
        name: String,
        makeAdapter: @escaping @MainActor () -> TestAgentSession = { TestAgentSession() }
    ) async throws -> (host: RemoteHost, server: RemoteAgentTestServer) {
        let extraToken = UUID().uuidString
        let extraServer = RemoteAgentTestServer(makeAdapter: makeAdapter)
        RemoteAgentTestProtocol.register(extraServer, for: extraToken)
        extraServers.append((extraToken, extraServer))
        let baseURL = "http://remote.test:8081/\(extraToken)/"
        let extraHost = try HostStore(context: container.mainContext).addRemote(
            name: name, basePath: host.basePath, hostname: "unused-\(name)", user: "test", identityFile: "",
            devServerURL: baseURL, prodServerURL: baseURL
        )
        await connections.connect(extraHost)
        return (extraHost, extraServer)
    }

    func tearDown() async {
        RemoteAgentTestProtocol.unregister(for: token)
        server.shutdown()
        for entry in extraServers {
            RemoteAgentTestProtocol.unregister(for: entry.token)
            entry.server.shutdown()
        }
        extraServers.removeAll()
        await servers.close()
        await connections.shutdown()
        session.invalidateAndCancel()
    }
}

@MainActor
final class RemoteAgentTestServer {
    private(set) var runtime: AgentRuntime
    private(set) var adapters: [TestAgentSession] = []
    private(set) var snapshotOpenCount = 0
    private var adapterFactory: @MainActor () -> TestAgentSession
    var fileResponse: ((String, [String: String]) throws -> (Int, Data))?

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
            if method == "GET", path.hasPrefix("files/"), let fileResponse {
                return try fileResponse(path, query)
            }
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
            snapshotOpenCount += 1
            return try (201, encode(runtime.openSnapshot(sessionID: id)))
        case ("GET", 2, "snapshots"), ("DELETE", 2, "snapshots"):
            return try handleSnapshot(id: id, method: method, rawSnapshotID: tail[1], query: query)
        case ("GET", 1, "changes"):
            return try await handleChanges(id: id, query: query)
        case ("POST", 1, "commands"):
            let command = try decode(AgentCommand.self, from: body)
            return try (202, encode(runtime.execute(sessionID: id, command: command)))
        case ("GET", 1, let endpoint?):
            return try await handleQuery(id: id, endpoint: endpoint, query: query)
        default:
            return encodeError(status: 404, code: "notFound", message: "経路が存在しません。")
        }
    }

    private func handleQuery(id: UUID, endpoint: String, query: [String: String]) async throws -> (Int, Data) {
        switch endpoint {
        case "models": return try (200, encode(await runtime.models(sessionID: id)))
        case "skills": return try (200, encode(await runtime.skills(sessionID: id)))
        case "status": return try (200, encode(await runtime.status(sessionID: id)))
        case "history": return try (200, encode(await runtime.history(sessionID: id, cursor: query["cursor"])))
        default: return encodeError(status: 404, code: "notFound", message: "経路が存在しません。")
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

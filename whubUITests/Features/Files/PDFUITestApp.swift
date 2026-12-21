#if DEBUG
import CoreGraphics
import SwiftData
import SwiftUI
import Synchronization
@testable import WhubCore

struct PDFUITestApp: App {
    var body: some Scene {
        Window("PDF UI Test", id: "pdf-ui-test") {
            PDFUITestContent()
        }
        .defaultSize(width: 900, height: 600)
        .restorationBehavior(.disabled)
        .modelContainer(for: [WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self], inMemory: true)
    }
}

private struct PDFUITestContent: View {
    @Environment(\.modelContext) private var context
    @StateObject private var files = FilesStore()
    @StateObject private var connections: RemoteConnectionStore
    @StateObject private var servers: RemoteServerStore
    @State private var host: RemoteHost?
    @State private var setupError: String?

    init() {
        let connections = RemoteConnectionStore { host in
            let process = try SSH.Connection(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
            return SSHConnectionService(configuration: try SSH.Configuration(hostname: host.hostname, user: host.user),
                                        master: process, controlDirectory: try SSHConnectionService.makeControlDirectory())
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PDFUITestProtocol.self]
        _connections = StateObject(wrappedValue: connections)
        _servers = StateObject(wrappedValue: RemoteServerStore(connections: connections,
            session: URLSession(configuration: configuration), forward: { _, _, _ in 31001 }, cancel: { _, _, _, _ in }))
    }

    var body: some View {
        VStack {
            if let setupError {
                Text(setupError)
            }
            if let host {
                HStack {
                    ForEach(["retry.pdf", "corrupt.pdf", "locked.pdf"], id: \.self) { name in
                        Button(name) {
                            let root = FileLocation.remote(hostID: host.persistentModelID, path: "/workspace/project")
                            files.open(root.appending(name), hosts: [host], connections: connections, servers: servers, root: root)
                        }
                    }
                }
            }
            EditorView()
                .environmentObject(files.activeEditor).environmentObject(files).environmentObject(files.git)
                .environmentObject(connections).environmentObject(servers)
        }
        .task {
            do {
                let fixture = try HostStore(context: context).addRemote(
                    name: "PDF fixture", basePath: "/workspace", hostname: "unused", user: "test", identityFile: "",
                    devServerURL: "http://remote.test:8081", prodServerURL: "http://remote.test:8080"
                )
                await connections.connect(fixture)
                if connections.connection(for: fixture) != nil {
                    host = fixture
                } else {
                    setupError = "PDF fixture connection failed"
                }
            } catch {
                setupError = error.localizedDescription
            }
        }
    }
}

private final class PDFUITestProtocol: URLProtocol, @unchecked Sendable {
    private static let attempts = Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", url.path == "/files/read-pdf",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.contains(URLQueryItem(name: "root", value: "/workspace/project")) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let path = query.first { $0.name == "path" }?.value
        if path == "retry.pdf", Self.attempts.withLock({ $0 += 1; return $0 == 1 }) {
            respond(url: url, status: 503, type: "application/json",
                    data: Data(#"{"error":{"code":"fixture","message":"PDF fixture request failed"}}"#.utf8))
            return
        }
        let data: Data?
        switch path {
        case "retry.pdf": data = Self.makePDF()
        case "corrupt.pdf": data = Data("%PDF-1.4\ntruncated".utf8)
        case "locked.pdf": data = Self.makePDF(locked: true)
        default: data = nil
        }
        guard let data else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        respond(url: url, status: 200, type: "application/pdf", data: data)
    }

    override func stopLoading() {}

    private func respond(url: URL, status: Int, type: String, data: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": type]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func makePDF(locked: Bool = false) -> Data? {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 200, height: 200)
        let options: [String: String] = locked ? [
            kCGPDFContextOwnerPassword as String: "fixture-owner",
            kCGPDFContextUserPassword as String: "fixture-reader"
        ] : [:]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &page, options as CFDictionary) else { return nil }
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }
}
#endif

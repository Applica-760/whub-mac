#if DEBUG
import CoreGraphics
import SwiftData
import SwiftUI
import Synchronization
@testable import WhubCore

struct PDFUITestApp: App {
    private let testsAutomaticMode = ProcessInfo.processInfo.environment["WHUB_PDF_TEST_AUTO"] == "1"

    var body: some Scene {
        Window("PDF UI Test", id: "pdf-ui-test") {
            if let path = ProcessInfo.processInfo.environment["WHUB_PDF_TEST_WORKSPACE"] {
                PDFWorkspaceUITestContent(base: URL(fileURLWithPath: path, isDirectory: true))
            } else {
                PDFUITestContent(testsAutomaticMode: testsAutomaticMode)
            }
        }
        .defaultSize(width: testsAutomaticMode ? 1100 : 900, height: 600)
        .restorationBehavior(.disabled)
        .modelContainer(for: [WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self], inMemory: true)
    }
}

private struct PDFWorkspaceUITestContent: View {
    let base: URL
    @Environment(\.modelContext) private var context
    @StateObject private var files = FilesStore()
    @StateObject private var pages = FeaturePageStore()
    @StateObject private var connections = RemoteConnectionStore()
    @StateObject private var servers: RemoteServerStore
    @State private var focus = ExplorerFocusNavigation()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var setupError: String?

    init(base: URL) {
        self.base = base
        let connections = RemoteConnectionStore()
        _connections = StateObject(wrappedValue: connections)
        _servers = StateObject(wrappedValue: RemoteServerStore(connections: connections))
    }

    var body: some View {
        AppLayout(columnVisibility: $columnVisibility, showsBottom: false, showsInspector: .constant(false)) {
            FeatureContentView(selection: pages.page, explorerFocus: focus.content, contentFocus: pages.contentFocus)
        } sidebar: {
            ExplorerView(store: files.explorer, focus: focus)
        } bottom: {
            EmptyView()
        } inspector: {
            EmptyView()
        } toolbar: {
            ToolbarItem(placement: .principal) { WorkspaceStatus(editor: files.activeEditor, error: setupError) }
        }
        .environment(\.explorerFocusNavigation, focus)
        .environmentObject(files).environmentObject(files.git).environmentObject(pages)
        .environmentObject(connections).environmentObject(servers)
        .task {
            do {
                let host = try HostStore(context: context).addLocal(name: "PDF fixture", basePath: base.path)
                let project = try ProjectStore(context: context).add(name: "pdf-fixture", gitURL: nil, host: host)
                let directory = URL(fileURLWithPath: project.path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard let pdf = PDFUITestProtocol.makePDF(pageCount: 5, width: 720, height: 405) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try pdf.write(to: directory.appendingPathComponent("landscape.pdf"))
                let folder = directory.appendingPathComponent("fixtures", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try Data().write(to: folder.appendingPathComponent("child.txt"))
                files.explorer.selectedLocation = .local(directory)
            } catch {
                setupError = error.localizedDescription
            }
        }
    }
}

private struct WorkspaceStatus: View {
    @ObservedObject var editor: EditorStore
    let error: String?

    var body: some View {
        if let error {
            Text(error)
        } else if let location = editor.selectedTab, !editor.isShowingDiff(location),
                  let file = editor.local.fileStores[location] {
            WorkspacePageStatus(file: file)
        } else {
            Text("PDF Workspace")
        }
    }
}

// The retained AppKit host does not expose its SwiftUI children to the XCUI test window.
private struct WorkspacePageStatus: View {
    @ObservedObject var file: LocalFileStore

    var body: some View {
        if !file.isLoading, case .binary = file.document.content {
            Text("workspace-page-\(file.pdfPresentation.page)")
        }
    }
}

private struct PDFUITestContent: View {
    let testsAutomaticMode: Bool
    @Environment(\.modelContext) private var context
    @StateObject private var files = FilesStore()
    @StateObject private var connections: RemoteConnectionStore
    @StateObject private var servers: RemoteServerStore
    @State private var host: RemoteHost?
    @State private var setupError: String?
    @State private var outsideText = ""
    @State private var limitsPDFWidth = false
    @State private var showsInspector = false

    init(testsAutomaticMode: Bool) {
        self.testsAutomaticMode = testsAutomaticMode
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
            if testsAutomaticMode {
                HStack {
                    Toggle("Constrain PDF width", isOn: $limitsPDFWidth)
                    Toggle("PDF test inspector", isOn: $showsInspector)
                }
            }
            if let setupError {
                Text(setupError)
            }
            if let host {
                HStack {
                    ForEach(["retry.pdf", "corrupt.pdf", "locked.pdf", "pages.pdf", "six-pages.pdf", "mixed-sizes.pdf"], id: \.self) { name in
                        Button(name) {
                            open(name, on: host)
                        }
                    }
                    TextField("PDF外の入力欄", text: $outsideText)
                        .onSubmit { open("pages.pdf", on: host) }
                }
            }
            EditorView()
                .environmentObject(files.activeEditor).environmentObject(files).environmentObject(files.git)
                .environmentObject(connections).environmentObject(servers)
                .frame(maxWidth: limitsPDFWidth ? 360 : .infinity)
        }
        .inspector(isPresented: $showsInspector) {
            Text("PDF inspector content")
                .inspectorColumnWidth(min: 680, ideal: 720, max: 740)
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

    private func open(_ name: String, on host: RemoteHost) {
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/workspace/project")
        files.open(root.appending(name), hosts: [host], connections: connections, servers: servers, root: root)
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
        case "pages.pdf": data = Self.makePDF(pageCount: 5, height: 480)
        case "six-pages.pdf": data = Self.makePDF(pageCount: 6, height: 480)
        case "mixed-sizes.pdf": data = Self.makePDF(pageSizes: [CGSize(width: 550, height: 350), CGSize(width: 1050, height: 520)])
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

    static func makePDF(locked: Bool = false, pageCount: Int = 1, width: CGFloat = 200, height: CGFloat = 200) -> Data? {
        makePDF(pageSizes: Array(repeating: CGSize(width: width, height: height), count: pageCount), locked: locked)
    }

    private static func makePDF(pageSizes: [CGSize], locked: Bool = false) -> Data? {
        guard let firstSize = pageSizes.first else { return nil }
        let data = NSMutableData()
        var firstPage = CGRect(origin: .zero, size: firstSize)
        let options: [String: String] = locked ? [
            kCGPDFContextOwnerPassword as String: "fixture-owner",
            kCGPDFContextUserPassword as String: "fixture-reader"
        ] : [:]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &firstPage, options as CFDictionary) else { return nil }
        for size in pageSizes {
            var box = CGRect(origin: .zero, size: size)
            let mediaBox = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            pdf.beginPDFPage([kCGPDFContextMediaBox as String: mediaBox] as CFDictionary)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return data as Data
    }
}
#endif

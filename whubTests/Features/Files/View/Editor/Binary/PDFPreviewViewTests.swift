import AppKit
import PDFKit
import SwiftData
import SwiftUI
import Synchronization
import Testing
@testable import WhubCore
@testable import whub

// PDF-F-008：単ページは縦に連なり、通常スクロールで2ページ目の下端と3ページ目の一部が見える位置に止められる。
// PDF-F-009：見開きの組は縦に連なり、通常スクロールで隣り合う組が両方見える位置に止められる。
// PDF-F-016：PDF上で⌘を押しながらスクロールすると拡大・縮小でき、⌘を離すと通常スクロールに戻る。
// 未作成：PDF-F-008〜PDF-F-009、PDF-F-016
// 実機確認：リモートからの取得と描画、ページや組の途中での停止、⌘の有無によるスクロールの切り替え。
@Suite @MainActor
struct PDFPreviewViewTests {
    // PDF-F-021：読み込んだPDFが破損していると判別できる。
    // PDF-F-023：パスワードが必要なPDFはロックされている旨を表示する。
    @Test(arguments: [false, true])
    func openingUnreadableLocalPDFProvidesTheReason(locked: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        if locked {
            try PDFTestFixture.passwordLocked(at: url)
            try #require(PDFDocument(url: url)?.isLocked == true)
        } else {
            try PDFTestFixture.corrupt.write(to: url)
        }

        // PDF-F-021・023 基準：破損とロックで異なる説明が表示される。
        let expected = locked ? "このPDFはパスワードでロックされています" : "PDFが破損しているため開けません"
        guard case .unavailable(let message) = PDFPreviewContent(fileURL: url) else {
            Issue.record("閲覧できないPDFが文書として読み込まれた")
            return
        }
        #expect(message == expected)
    }

    // PDF-F-002：FilesでリモートPDFを開くと、取得したPDFがメインコンテンツ領域に表示され、ローカルと同じ操作で閲覧できる。
    @Test func openingRemotePDFShowsTheSharedViewer() async throws {
        PDFResponseProtocol.receivedRequest.withLock { $0 = nil }
        let container = try ModelContainer(for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "PDF fixture", basePath: "/workspace", hostname: "unused", user: "test", identityFile: "",
            devServerURL: "http://remote.test:8081", prodServerURL: "http://remote.test:8080"
        )
        let connections = RemoteConnectionStore { host in
            let process = try SSH.Connection(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
            return SSHConnectionService(configuration: try SSH.Configuration(hostname: host.hostname, user: host.user),
                                        master: process, controlDirectory: try SSHConnectionService.makeControlDirectory())
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PDFResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        let servers = RemoteServerStore(connections: connections, session: session, forward: { _, _, _ in 31001 },
                                        cancel: { _, _, _, _ in })
        defer {
            session.invalidateAndCancel()
            Task {
                await servers.close()
                await connections.shutdown()
            }
        }
        await connections.connect(host)
        try #require(connections.connection(for: host) != nil)

        let files = FilesStore()
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/workspace/project")
        let location = root.appending("slides + notes.pdf")
        let editor = files.activeEditor
        let content = NSHostingView(rootView: EditorView()
            .environmentObject(editor).environmentObject(files).environmentObject(files.git)
            .environmentObject(connections).environmentObject(servers).modelContainer(container))
        let window = TabTestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.contentView = nil; window.close() }

        files.open(location, hosts: [host], connections: connections, servers: servers, root: root)
        try #require(editor.selectedTab == .file(location))
        try await waitForEditorTest { PDFResponseProtocol.receivedRequest.withLock { $0 != nil } }
        let request = try #require(PDFResponseProtocol.receivedRequest.withLock { $0 })
        try #require(request.url?.path == "/files/read-pdf", "リモートPDFをテキスト取得に渡さない")

        // PDF-F-002 基準：PDFの読み込み後に共通ビューアの表示モード操作が表示される。
        let showsViewer = await testEventually {
            content.layoutSubtreeIfNeeded()
            return Self.viewerLabels(in: content).isSuperset(of: ["単ページ", "見開き"])
        }
        #expect(showsViewer, "取得したPDFが共通ビューアに表示されていない")
    }

    private static func viewerLabels(in view: NSView) -> Set<String> {
        var labels = Set<String>()
        var visited = Set<ObjectIdentifier>()
        func collect(_ element: AnyObject) {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return }
            if let accessibility = element as? any NSAccessibilityProtocol {
                if let label = accessibility.accessibilityLabel() { labels.insert(label) }
                if let title = accessibility.accessibilityTitle() { labels.insert(title) }
                for child in accessibility.accessibilityChildren() ?? [] { collect(child as AnyObject) }
            }
            if let view = element as? NSView {
                for subview in view.subviews { collect(subview) }
            }
        }
        collect(view)
        return labels
    }
}

private final class PDFResponseProtocol: URLProtocol, @unchecked Sendable {
    static let receivedRequest = Mutex<URLRequest?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.path.hasPrefix("/files/") { Self.receivedRequest.withLock { $0 = request } }
        guard request.httpMethod == "GET", url.path == "/files/read-pdf",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.contains(URLQueryItem(name: "root", value: "/workspace/project")),
              query.contains(URLQueryItem(name: "path", value: "slides + notes.pdf")),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/pdf"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: PDFTestFixture.utf8CompatibleSinglePage)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

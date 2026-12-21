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
    enum RemoteResult: CaseIterable { case readable, corrupt, locked }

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
    // PDF-F-020：リモートPDFの取得に失敗した場合、失敗とリロードボタンが表示される。
    // PDF-F-024：リモートPDFの取得中はインジケータが表示される。
    // PDF-F-028：リロードで同じPDFの取得中に戻り、成功するとPDFが表示される。
    // 失敗・破損・ロックの表示とリロードボタン操作はPDFUITestsで検証する。
    @Test(.serialized, arguments: RemoteResult.allCases)
    func retryingRemotePDFUsesTheSharedViewer(result: RemoteResult) async throws {
        PDFResponseProtocol.requests.withLock { $0.removeAll() }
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
            PDFResponseProtocol.requests.withLock { $0.removeAll() }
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

        func showsProgress() -> Bool {
            content.layoutSubtreeIfNeeded()
            return !tabTestViews(in: content, of: NSProgressIndicator.self).isEmpty
        }

        try await waitForEditorTest { PDFResponseProtocol.requests.withLock { $0.count == 1 } }
        let initial = try #require(PDFResponseProtocol.requests.withLock { $0.first })
        // PDF-F-024 基準：応答を保留している間に進捗が表示される。
        #expect(await testEventually { showsProgress() })
        initial.fail()

        let remote = try #require(editor.remote.fileStores[location])
        // PDF-F-020 基準：取得失敗が表示用の状態に伝わり、取得中の表示が消える。
        try #require(await testEventually {
            guard case .failed(let reason) = remote.state else { return false }
            return !reason.isEmpty && !showsProgress()
        })
        remote.refresh()
        try await waitForEditorTest { PDFResponseProtocol.requests.withLock { $0.count == 2 } }
        let retry = try #require(PDFResponseProtocol.requests.withLock { $0.last })
        // PDF-F-028 基準：同じPDFのリクエストが送られ、応答を待つ間は取得中に戻る。
        #expect(retry.request.url == initial.request.url)
        #expect(await testEventually { showsProgress() })

        if result == .readable {
            retry.succeed(with: PDFTestFixture.utf8CompatibleSinglePage)
            // PDF-F-002 基準：PDFの読み込み後に共通ビューアの表示モード操作が表示される。
            #expect(await testEventually {
                content.layoutSubtreeIfNeeded()
                return Self.viewerLabels(in: content).isSuperset(of: ["単ページ", "見開き"])
            })
        } else {
            let bytes: Data
            let expected: String
            if result == .locked {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
                defer { try? FileManager.default.removeItem(at: url) }
                try PDFTestFixture.passwordLocked(at: url)
                bytes = try Data(contentsOf: url)
                expected = "このPDFはパスワードでロックされています"
            } else {
                bytes = PDFTestFixture.corrupt
                expected = "PDFが破損しているため開けません"
            }
            retry.succeed(with: bytes)

            // PDF-F-021・023 基準：取得したPDFでも共通ビューアが破損・ロックを区別する。
            try await waitForEditorTest { remote.pdfFile != nil }
            let pdf = try #require(remote.pdfFile)
            guard case .unavailable(let message) = PDFPreviewContent(fileURL: pdf.url) else {
                Issue.record("取得した閲覧不能PDFが文書として読み込まれた")
                return
            }
            #expect(message == expected)
        }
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
    static let requests = Mutex<[PDFResponseProtocol]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard request.httpMethod == "GET", url.path == "/files/read-pdf",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.contains(URLQueryItem(name: "root", value: "/workspace/project")),
              query.contains(URLQueryItem(name: "path", value: "slides + notes.pdf")) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.requests.withLock { $0.append(self) }
    }

    func fail() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    func succeed(with bytes: Data) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/pdf"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

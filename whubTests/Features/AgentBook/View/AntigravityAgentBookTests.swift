import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import WhubCore
@testable import WhubAgent
@testable import whub

@Suite(.serialized) @MainActor
struct AntigravityAgentBookTests {
    private static let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path

    // AG-F-017：AgentBookでAntigravityを選ぶと、ローカルの作業ディレクトリでタブを開いて会話を始められる。
    @Test(.timeLimit(.minutes(1)))
    func selectsAntigravityAndStartsLocalConversationInAgentBook() async throws {
        let database = try makeContainer()
        let sessionID = "agentbook-local-session"
        var newSessionCWD: String?
        let runtime = AgentRuntime(makeAdapter: { kind in
            guard kind == .antigravity else { return TestAgentSession() }
            return AntigravityAdapter(request: { method, params, receive in
                switch method {
                case "initialize":
                    return ["protocolVersion": 1]
                case "session/new":
                    newSessionCWD = params["cwd"] as? String
                    return ["sessionId": sessionID]
                case "session/prompt":
                    try receive(try Self.jsonLine([
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": [
                            "sessionId": sessionID,
                            "update": ["sessionUpdate": "agent_message_chunk",
                                       "content": ["type": "text", "text": "ローカルで開始しました"]],
                        ],
                    ]))
                    return ["stopReason": "end_turn"]
                default:
                    throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
                }
            })
        })
        let book = AgentBookStore(context: database.mainContext, runtime: runtime, notify: { _ in })
        defer { book.disconnect() }

        for _ in 0..<AgentKind.allCases.count where book.selectedTab.store.agentKind != .antigravity {
            book.selectNextKind(in: book.selectedTabID)
        }
        try #require(book.selectedTab.store.agentKind == .antigravity)

        await book.connect(book.selectedTabID)
        let store = book.selectedTab.store
        #expect(store.isConnected)
        #expect(store.directory == Self.workspace)

        await store.send([.text("こんにちは")])
        #expect(await testEventually { !store.isBusy && store.exchanges.first?.status == .completed })
        #expect(newSessionCWD == Self.workspace)
        #expect(store.exchanges.first?.input == [.text("こんにちは")])
        #expect(store.exchanges.first?.answers.first?.agentBookText == "ローカルで開始しました")
    }

    // AG-F-018：コマンド実行の承認待ちになると、AgentBookの承認欄に実行予定のコマンドが表示される。
    @Test(.timeLimit(.minutes(1)))
    func displaysPendingAntigravityCommandInAgentBookApprovalView() async throws {
        let database = try makeContainer()
        let sessionID = "agentbook-approval-session"
        let command = "git status --short"
        let releasePrompt = AsyncStream<Void>.makeStream()
        let runtime = AgentRuntime(makeAdapter: { kind in
            guard kind == .antigravity else { return TestAgentSession() }
            return AntigravityAdapter(request: { method, _, receive in
                switch method {
                case "initialize":
                    return ["protocolVersion": 1]
                case "session/new":
                    return [
                        "sessionId": sessionID,
                        "configOptions": [[
                            "id": "model", "category": "model", "type": "select",
                            "currentValue": "model-alpha",
                            "options": [["value": "model-alpha", "name": "Model Alpha"]],
                        ]],
                    ]
                case "session/prompt":
                    try receive(try Self.jsonLine([
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "session/request_permission",
                        "params": [
                            "sessionId": sessionID,
                            "toolCall": [
                                "toolCallId": "exec-1",
                                "title": "コマンドを実行",
                                "kind": "execute",
                                "rawInput": ["command": command],
                            ],
                            "options": [
                                ["optionId": "allow", "name": "許可", "kind": "allow_once"],
                                ["optionId": "reject", "name": "拒否", "kind": "reject_once"],
                            ],
                        ],
                    ]))
                    var signals = releasePrompt.stream.makeAsyncIterator()
                    guard await signals.next() != nil else { throw CancellationError() }
                    return ["stopReason": "end_turn"]
                default:
                    throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
                }
            })
        })
        let book = AgentBookStore(context: database.mainContext, kind: .antigravity, runtime: runtime, notify: { _ in })
        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        let host = NSHostingView(rootView: AgentBookView(store: book)
            .environmentObject(FeaturePageStore())
            .environmentObject(FilesStore())
            .environmentObject(connections)
            .environmentObject(servers))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        host.frame = content.bounds
        content.addSubview(host)
        defer {
            releasePrompt.continuation.finish()
            host.removeFromSuperview()
            window.close()
            book.disconnect()
        }

        let store = book.selectedTab.store
        try #require(await testEventually {
            host.layoutSubtreeIfNeeded()
            return store.isConnected
        })
        await store.send([.text("変更を確認して")])

        var capturedTexts = Set<String>()
        let showsCommand = await testEventually {
            host.layoutSubtreeIfNeeded()
            capturedTexts = Self.renderedTexts(in: host)
            return store.exchanges.last?.pendingRequests.first?.isApproval == true
                && capturedTexts.contains(command)
        }
        #expect(showsCommand, "承認欄の表示テキストにコマンドが見つからなかった: \(capturedTexts.sorted())")
        releasePrompt.continuation.yield(())
    }

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.insert(LocalHost(name: "Local", basePath: Self.workspace))
        try container.mainContext.save()
        return container
    }

    private static func renderedTexts(in view: NSView) -> Set<String> {
        var texts = Set<String>()
        var visited = Set<ObjectIdentifier>()
        func collect(_ element: AnyObject) {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return }
            if let accessibility = element as? any NSAccessibilityProtocol {
                if let value = accessibility.accessibilityValue() as? String, !value.isEmpty { texts.insert(value) }
                if let label = accessibility.accessibilityLabel(), !label.isEmpty { texts.insert(label) }
                if let title = accessibility.accessibilityTitle(), !title.isEmpty { texts.insert(title) }
                for child in accessibility.accessibilityChildren() ?? [] {
                    collect(child as AnyObject)
                }
            }
            if let nsView = element as? NSView {
                for subview in nsView.subviews { collect(subview) }
            }
        }
        collect(view)
        return texts
    }

    private static func jsonLine(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import WhubAgent
@testable import WhubCore
@testable import whub

@Suite(.serialized) @MainActor
struct AgentBookReconnectTests {
    // AGENTBOOK-F-007：リモート接続が切断から接続済みへ復帰したとき、選択中タブだけでなく非選択タブのリモートAgentBookタブも自動で再接続し、回収済み（404）でも自動復旧して会話へ再アタッチされる。
    @Test(.timeLimit(.minutes(1)))
    func reconnectsSelectedAndHiddenRemoteTabsAndRecoversFromNotFound() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }

        let book = AgentBookStore(context: fixture.container.mainContext,
                                  runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }), notify: { _ in })
        defer { book.disconnect() }

        let hiddenTab = try await openRemoteTab(in: book, fixture: fixture,
                                                conversationID: "conv-hidden", answer: "Hidden answer")
        book.add()
        let selectedTab = try await openRemoteTab(in: book, fixture: fixture,
                                                  conversationID: "conv-selected", answer: "Selected answer")
        #expect(book.selectedTabID == selectedTab.id)

        let (window, hostView) = mount(book: book, fixture: fixture)
        defer { window.contentView = nil; window.close() }
        hostView.layoutSubtreeIfNeeded()

        await fixture.connections.disconnect(fixture.host)
        fixture.server.restart { self.makeResumableAdapter() }
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return !hiddenTab.store.isConnected && !selectedTab.store.isConnected
        })

        await fixture.connections.connect(fixture.host)

        // AGENTBOOK-F-007 基準：選択中タブと非選択タブの両方が404回収後に自動復旧し、元の会話へエラーなしで再アタッチされる。
        let expectedTabs = [(selectedTab, "conv-selected"), (hiddenTab, "conv-hidden")]
        let recovered = await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return fixture.server.runtime.list().count == 2 && expectedTabs.allSatisfy { tab, conversationID in
                tab.store.isConnected && tab.store.errorMessage == nil
                    && tab.store.conversationID == conversationID
                    && tab.store.exchanges.first?.answers.first?.agentBookText == "Restored \(conversationID)"
            }
        }
        if !recovered {
            #expect(fixture.server.runtime.list().count == 2)
            for (tab, conversationID) in expectedTabs {
                #expect(tab.store.isConnected, "Expected an active connection for \(conversationID)")
                #expect(tab.store.errorMessage == nil, "Unexpected error for \(conversationID)")
                #expect(tab.store.conversationID == conversationID)
                #expect(tab.store.exchanges.first?.answers.first?.agentBookText == "Restored \(conversationID)")
            }
        }
        #expect(recovered)
    }

    // AGENTBOOK-F-008：特定のリモートホストが接続済みへ復帰しても、ローカルタブや別ホストのリモートタブへは不要な再接続を行わない。
    @Test(.timeLimit(.minutes(1)))
    func doesNotReconnectLocalOrOtherRemoteHostTabsOnHostRecovery() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let otherRemote = try await fixture.addRemoteHost(name: "other")

        var localAdapters: [TestAgentSession] = []
        let book = AgentBookStore(context: fixture.container.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let adapter = TestAgentSession(); localAdapters.append(adapter); return adapter
        }), notify: { _ in })
        defer { book.disconnect() }
        let (window, hostView) = mount(book: book, fixture: fixture)
        defer { window.contentView = nil; window.close() }

        let localTab = book.selectedTab
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return localTab.store.isConnected
        })

        book.add()
        #expect(book.changeHost(otherRemote.host, in: book.selectedTabID, servers: fixture.servers))
        let otherHostTab = book.selectedTab
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return otherHostTab.store.isConnected
        })

        book.add()
        #expect(book.changeHost(fixture.host, in: book.selectedTabID, servers: fixture.servers))
        let recoveringTab = book.selectedTab
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return recoveringTab.store.isConnected
        })

        let localAdaptersBefore = localAdapters.count
        let otherSnapshotsBefore = otherRemote.server.snapshotOpenCount
        let otherSessionIDsBefore = otherRemote.server.runtime.list().map(\.id)

        await fixture.connections.disconnect(fixture.host)
        fixture.server.restart()
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return !recoveringTab.store.isConnected
        })

        await fixture.connections.connect(fixture.host)
        try #require(await testEventually {
            hostView.layoutSubtreeIfNeeded()
            return recoveringTab.store.isConnected && fixture.server.runtime.list().count == 1
        })
        try await Task.sleep(for: .milliseconds(200))

        // AGENTBOOK-F-008 基準：別ホストの復帰でローカルタブは再作成・再接続されず既存セッションを維持する。
        #expect(localAdapters.count == localAdaptersBefore)
        #expect(localTab.store.isConnected && !localAdapters[0].isClosed)

        // AGENTBOOK-F-008 基準：別ホストの復帰で別リモートホストのタブは不要なsnapshot再取得を行わない。
        #expect(otherRemote.server.snapshotOpenCount == otherSnapshotsBefore)
        #expect(otherRemote.server.runtime.list().map(\.id) == otherSessionIDsBefore)
        #expect(otherHostTab.store.isConnected)
    }

    private func mount(book: AgentBookStore, fixture: RemoteAgentFixture) -> (TestKeyWindow, NSView) {
        let hostView = NSHostingView(rootView: AgentBookView()
            .environmentObject(book)
            .environmentObject(FilesStore())
            .environmentObject(fixture.connections)
            .environmentObject(fixture.servers))
        let window = TestKeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostView
        return (window, hostView)
    }

    private func openRemoteTab(
        in book: AgentBookStore,
        fixture: RemoteAgentFixture,
        conversationID: String,
        answer: String
    ) async throws -> AgentBookTabStore {
        #expect(book.changeHost(fixture.host, in: book.selectedTabID, servers: fixture.servers))
        let tab = book.selectedTab
        await book.connect(tab.id)
        try #require(tab.store.isConnected)
        let adapter = try #require(fixture.server.adapters.last)
        adapter.sendAction = { _ in
            adapter.emit(.conversationIDChanged(conversationID))
            adapter.emit(.output(.message(.init(id: "a-\(conversationID)", role: .answer, title: "Answer",
                                               content: .markdown(answer), status: .completed))))
            adapter.emit(.completed)
        }
        await tab.store.send([.text("Prompt \(conversationID)")])
        try #require(await testEventually { tab.store.conversationID == conversationID && !tab.store.isBusy })
        return tab
    }

    private func makeResumableAdapter() -> TestAgentSession {
        let adapter = TestAgentSession()
        adapter.resumeAction = { entry in
            var exchange = WhubAgent.AgentExchange(input: [.text("Prompt \(entry.id)")])
            exchange.outputs = [.message(.init(id: "r-\(entry.id)", role: .answer, title: "Answer",
                                               content: .markdown("Restored \(entry.id)"), status: .completed))]
            exchange.status = .completed
            return AgentHistorySnapshot(entry: entry, exchanges: [exchange], selectedModelOption: nil)
        }
        return adapter
    }
}

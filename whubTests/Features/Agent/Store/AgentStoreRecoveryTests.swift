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

    @Test func ignoresStaleModelLoadFailureAfterRemoteReconnect() async throws {
        let fixture = try await RemoteAgentFixture()
        defer { Task { await fixture.tearDown() } }
        let store = AgentStore(kind: .codex, target: fixture.target)
        defer { store.disconnect() }

        await store.connect(directory: "/workspace")
        let initialAdapter = try #require(fixture.server.adapters.last)
        var releaseModels: CheckedContinuation<Void, Never>?
        var startedModels = false
        initialAdapter.modelsAction = {
            startedModels = true
            await withCheckedContinuation { releaseModels = $0 }
            throw AgentError(.notFound, "stale model error")
        }

        let staleLoad = Task { await store.loadModelOptions() }
        try #require(await testEventually { startedModels && releaseModels != nil })

        fixture.server.restart()
        await store.connect(directory: "/workspace", reconnect: true)
        #expect(store.isConnected && store.errorMessage == nil)

        releaseModels?.resume()
        await staleLoad.value

        #expect(store.isConnected)
        #expect(store.errorMessage == nil)
        #expect(store.modelOptionsError == nil)
    }
}

private func testRemoteExchange(_ text: String) -> WhubAgent.AgentExchange {
    var exchange = WhubAgent.AgentExchange(input: [.text(text)])
    exchange.outputs = [.message(.init(id: "a", role: .answer, title: "Answer",
                                       content: .markdown("Answer"), status: .completed))]
    exchange.status = .completed
    return exchange
}

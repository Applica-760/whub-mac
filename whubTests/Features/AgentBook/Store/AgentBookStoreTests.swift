import AppKit
import Combine
import SwiftData
import SwiftUI
import Testing
@testable import WhubCore
@testable import WhubAgent
@testable import whub

@Suite @MainActor
struct AgentBookStoreTests {
    @Test func notificationsFollowTabsAcrossReorderingAndRemoval() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        var backends: [TestAgentSession] = []
        var sounds: [String] = []
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let session = TestAgentSession(); backends.append(session); return session
        }), notify: { sounds.append($0) })
        defer { book.disconnect() }
        for _ in 0..<6 { book.add() }
        let ids = book.tabs.map(\.id)
        for tab in book.tabs { await tab.store.connect(directory: "/project") }
        for index in [1, 3] {
            await book.tabs[index].store.connect(directory: "/project")
            await book.tabs[index].store.send([.text("work")])
            backends[index].emit(.completed)
        }
        #expect(await testEventually { book.completedTabIDs == [ids[1], ids[3]] })
        #expect(sounds == ["Glass", "Glass"])
        book.move(ids[3], before: ids[0])
        #expect(book.completedTabIDs == [ids[1], ids[3]])
        let visible = roundTabVisibleRange(count: book.tabs.count, selectedIndex: 6)
        #expect(visible.count == 5 && visible.contains(6))
        book.select(ids[1])
        #expect(book.completedTabIDs == [ids[3]])
        book.remove(ids[3])
        backends[3].emit(.completed)
        #expect(!book.completedTabIDs.contains(ids[3]) && backends[3].isClosed)
    }

    @Test func newConversationReplacesOnlyItsOwnStateAndLastTabRemains() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        var backends: [TestAgentSession] = []
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let session = TestAgentSession(); backends.append(session); return session
        }), notify: { _ in })
        defer { book.disconnect() }
        let first = book.selectedTab
        await first.store.connect(directory: "/project")
        first.store.draft = [.text("draft")]
        book.add()
        let second = book.selectedTab
        second.store.draft = [.text("keep")]
        #expect(book.newConversation(in: first.id))
        #expect(backends[0].isClosed && book.tabs[0].id != first.id)
        #expect(book.tabs[0].store.draft.isEmpty && second.store.draft == [.text("keep")])
        book.remove(second.id)
        let remaining = book.selectedTabID
        book.remove(remaining)
        #expect(book.tabs.count == 1 && book.selectedTabID != remaining)
    }

    @Test func successfulResumeReplacesSourceInPlaceAndReusesExistingConversation() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }), notify: { _ in })
        defer { book.disconnect() }
        let source = book.selectedTab
        source.store.draft = [.text("discard after success")]
        let entry = testHistoryEntry()
        #expect(await book.resume(entry, replacing: source.id))
        #expect(book.tabs.count == 1 && source.store.isClosed)
        let resumed = book.selectedTab
        #expect(resumed.store.conversationID == entry.id && resumed.store.exchanges.count == 1)
        book.add()
        let empty = book.selectedTabID
        #expect(await book.resume(entry, replacing: empty))
        #expect(book.tabs.count == 1 && book.selectedTabID == resumed.id)
    }

    @Test func failedOrCancelledResumeDoesNotReplaceSource() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        var reply: CheckedContinuation<AgentHistorySnapshot, Error>?
        let entry = testHistoryEntry()
        let failedBook = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let session = TestAgentSession()
            session.resumeAction = { _ in throw CodexAgentError(message: "failed") }
            return session
        }), notify: { _ in })
        defer { failedBook.disconnect() }
        let failedSource = failedBook.selectedTab
        failedSource.store.draft = [.text("keep")]
        #expect(await failedBook.resume(entry, replacing: failedSource.id) == false)
        #expect(failedBook.selectedTabID == failedSource.id && failedSource.store.draft == [.text("keep")])
        let pendingBook = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let session = TestAgentSession()
            session.resumeAction = { _ in try await withCheckedThrowingContinuation { reply = $0 } }
            return session
        }), notify: { _ in })
        defer { pendingBook.disconnect() }
        let original = pendingBook.selectedTabID
        let loading = Task { await pendingBook.resume(entry, replacing: original) }
        defer { reply?.resume(throwing: CancellationError()) }
        try #require(await testEventually { reply != nil })
        pendingBook.remove(original)
        reply?.resume(returning: AgentHistorySnapshot(entry: entry, exchanges: [], selectedModelOption: nil))
        reply = nil
        #expect(await loading.value == false)
        #expect(pendingBook.tabs.count == 1 && pendingBook.selectedTabID != original)
    }

    @Test func busyTabCannotResumeOrResetAndKindChangePreservesDraft() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        let backend = TestAgentSession()
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in backend }), notify: { _ in })
        defer { book.disconnect() }
        let source = book.selectedTab
        source.store.draft = [.text("keep")]
        await source.store.connect(directory: "/project")
        await source.store.send([.text("running")])
        #expect(await book.resume(testHistoryEntry(), replacing: source.id) == false)
        #expect(!book.newConversation(in: source.id))
        #expect(!book.changeKind(.claudeCode, in: source.id))
        let fresh = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in TestAgentSession() }), notify: { _ in })
        defer { fresh.disconnect() }
        fresh.selectedTab.store.draft = [.text("draft")]
        fresh.selectNextKind(in: fresh.selectedTabID)
        #expect(fresh.selectedTab.store.agentKind == .claudeCode)
        #expect(fresh.selectedTab.store.draft == [.text("draft")])
        fresh.selectNextKind(in: fresh.selectedTabID)
        #expect(fresh.selectedTab.store.agentKind == .antigravity)
        fresh.selectNextKind(in: fresh.selectedTabID)
        #expect(fresh.selectedTab.store.agentKind == .copilot)
        fresh.selectNextKind(in: fresh.selectedTabID)
        #expect(fresh.selectedTab.store.agentKind == .codex)
    }

    // AGENTBOOK-F-001：空のタブは初期化中でも、選んだHostまたはAgentをすぐ反映する。
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func changesSelectionWhileEmptyTabIsConnecting(changeHost: Bool) async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        let remote = RemoteHost(name: "Remote", basePath: "/", hostname: "unused", user: "test", identityFile: "")
        context.mainContext.insert(remote)
        try context.mainContext.save()
        var initialization: (id: Any, receive: CopilotAdapter.Incoming)?
        let runtime = AgentRuntime(makeAdapter: { _ in
            CopilotAdapter(start: { _ in }, write: { message, receive in
                try #require(message["method"] as? String == "initialize")
                initialization = (try #require(message["id"]), receive)
            })
        })
        let book = AgentBookStore(context: context.mainContext, kind: .copilot, runtime: runtime, notify: { _ in })
        let servers = RemoteServerStore(connections: RemoteConnectionStore())
        defer { book.disconnect() }
        let original = book.selectedTab
        let connecting = Task { await book.connect(original.id) }
        defer { connecting.cancel() }
        try #require(await testEventually { initialization != nil })
        let pending = try #require(initialization)

        // AGENTBOOK-F-001 基準：初期化の応答を返す前に、選択とタブの表示が切り替わる。
        if changeHost {
            #expect(book.changeHost(remote, in: original.id, servers: servers))
            #expect(book.selectedTab.store.target.host?.persistentModelID == remote.persistentModelID)
        } else {
            #expect(book.changeKind(.claudeCode, in: original.id))
            #expect(book.selectedTab.store.agentKind == .claudeCode)
        }

        try pending.receive(JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": pending.id, "result": ["protocolVersion": 1],
        ]))
        await connecting.value
    }

    // APPR-F-002：複数タブに未処理の承認・質問要求があるとき、選択中タブの要求を最優先し、解消後は他タブの要求を到着順（FIFO）で対象にする。
    @Test(.timeLimit(.minutes(1)))
    func pendingRequestQueuePrioritizesSelectedTabThenFIFO() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        var backends: [TestAgentSession] = []
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let session = TestAgentSession(); backends.append(session); return session
        }), notify: { _ in })
        defer { book.disconnect() }
        book.add(); book.add()
        let ids = book.tabs.map(\.id)
        for tab in book.tabs {
            await tab.store.connect(directory: "/project")
            await tab.store.send([.text("work")])
        }
        book.select(ids[0])
        try #require(await testEventually { book.tabs.allSatisfy { $0.store.exchanges.count == 1 } })

        var changeCount = 0
        let cancellable = book.objectWillChange.sink { changeCount += 1 }
        defer { cancellable.cancel() }

        for step in 1...3 {
            let chunk = WhubAgent.AgentMessage(id: "msg-1", role: .answer, title: "", content: .text("chunk-\(step)"), status: .running)
            backends[0].emit(.output(.message(chunk)))
            backends[1].emit(.output(.message(chunk)))
        }
        try #require(await testEventually {
            book.tabs[0].store.exchanges.last?.outputs.contains(where: { $0.id == "msg-1" }) == true
        })
        // 要求キューに変化がない通常ストリーム更新では AgentBookStore 全体を再評価させない。
        #expect(changeCount == 0)

        let req2 = approvalRequest(id: "req-2", command: "cmd-2")
        let req1 = approvalRequest(id: "req-1", command: "cmd-1")
        let req0 = approvalRequest(id: "req-0", command: "cmd-0")
        backends[2].emit(.output(.request(req2)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-2" })
        #expect(changeCount > 0)
        backends[1].emit(.output(.request(req1)))
        try #require(await testEventually { book.pendingRequests.count == 2 })
        // APPR-F-002 基準：選択中タブに要求がない間は到着順（FIFO）で先頭を選ぶ。
        #expect(book.activePendingRequest?.tabID == ids[2] && book.activePendingRequest?.request.id == "req-2")

        let countBeforeFollowup = changeCount
        backends[0].emit(.output(.message(.init(id: "msg-2", role: .answer, title: "", content: .text("more"), status: .running))))
        try #require(await testEventually { book.tabs[0].store.exchanges.last?.outputs.contains(where: { $0.id == "msg-2" }) == true })
        #expect(changeCount == countBeforeFollowup)

        backends[0].emit(.output(.request(req0)))
        try #require(await testEventually { book.pendingRequests.count == 3 })
        // APPR-F-002 基準：選択中タブに要求が来たら最優先になる。
        #expect(book.activePendingRequest?.tabID == ids[0] && book.activePendingRequest?.request.id == "req-0")

        var resolved0 = req0; resolved0.outcome = .accepted
        backends[0].emit(.output(.request(resolved0)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-2" })
        // APPR-F-002 基準：選択中タブの要求解消後は他タブの FIFO 先頭へ戻る。
        #expect(book.activePendingRequest?.tabID == ids[2])

        var resolved2 = req2; resolved2.outcome = .accepted
        backends[2].emit(.output(.request(resolved2)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-1" })
        #expect(book.activePendingRequest?.tabID == ids[1])
    }

    // APPR-F-003：非選択タブや他ペイン操作中でも、⇧⌘↩・⇧⌘⌫ により対象（選択中優先→FIFO先頭）の承認要求を承認・拒否できる（3択以上の選択肢がある場合は最初の許可・拒否オプションを送信する）。
    @Test(.timeLimit(.minutes(1)))
    func shortcutActionsRespondToActiveApprovalAcrossTabsAndScopedOptions() async throws {
        let context = try AgentBookTestHelpers.workspaceContainer()
        var backends: [TestAgentSession] = []
        var sentByTab: [[(String, WhubAgent.AgentResponse)]] = []
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let index = backends.count
            sentByTab.append([])
            let session = TestAgentSession()
            session.respondAction = { sentByTab[index].append(($0, $1)) }
            backends.append(session)
            return session
        }), notify: { _ in })
        defer { book.disconnect() }
        book.add(); book.add()
        let ids = book.tabs.map(\.id)
        for tab in book.tabs {
            await tab.store.connect(directory: "/project")
            await tab.store.send([.text("work")])
        }
        book.select(ids[0])

        let scoped = approvalRequest(id: "req-scoped", command: "git status", options: [
            .init(id: "allow-once", label: "Allow once", isAllow: true),
            .init(id: "allow-always", label: "Allow always", isAllow: true),
            .init(id: "reject-once", label: "Reject once", isAllow: false),
        ])
        let binary = approvalRequest(id: "req-binary", command: "rm -rf tmp")
        backends[1].emit(.output(.request(scoped)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-scoped" })
        backends[2].emit(.output(.request(binary)))
        try #require(await testEventually { book.pendingRequests.count == 2 })

        // APPR-F-003 基準：非選択タブの3択承認へ ⇧⌘↩ を送ると最初の許可オプションが送信される。
        #expect(await book.submitActiveRequest() == true)
        #expect(sentByTab[1].count == 1 && sentByTab[1].first?.0 == "req-scoped")
        #expect(sentByTab[1].first?.1 == .approvalOption(id: "allow-once"))

        var resolvedScoped = scoped; resolvedScoped.outcome = .accepted
        backends[1].emit(.output(.request(resolvedScoped)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-binary" })

        // APPR-F-003 基準：次の非選択タブの2択承認へ ⇧⌘⌫ を送ると拒否が送信される。
        #expect(await book.rejectActiveApproval() == true)
        #expect(sentByTab[2].count == 1 && sentByTab[2].first?.0 == "req-binary")
        #expect(sentByTab[2].first?.1 == .approval(allow: false))
    }

    private func approvalRequest(id: String, command: String, options: [WhubAgent.AgentApprovalRequest.Option] = []) -> WhubAgent.AgentRequest {
        WhubAgent.AgentRequest(
            id: id,
            kind: .approval(.init(reason: "Run", command: command, directory: nil,
                                  changePreview: nil, permissionsDescription: nil, details: nil, options: options))
        )
    }
}

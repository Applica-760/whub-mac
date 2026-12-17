import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import WhubCore
@testable import WhubAgent
@testable import whub

@Suite @MainActor
struct CopilotAgentBookTests {
    // CP-F-001：AgentBookでCopilotを選ぶと、Copilotと識別できるタブで選択した作業ディレクトリの会話を開始できる。
    @Test(.timeLimit(.minutes(1)))
    func selectsCopilotAndStartsLocalConversationInAgentBook() async throws {
        let directory = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let database = try makeContainer(directory: directory)
        var backend: TestAgentSession?
        let runtime = AgentRuntime(makeAdapter: { kind in
            let session = TestAgentSession(kind: kind)
            backend = session
            return session
        })
        let book = AgentBookStore(context: database.mainContext, runtime: runtime, notify: { _ in })
        defer { book.disconnect() }

        for _ in AgentKind.allCases where book.selectedTab.store.agentKind.rawValue != "copilot" {
            book.selectNextKind(in: book.selectedTabID)
        }
        let tab = book.selectedTab
        // CP-F-001 基準：既定の候補を切り替えてCopilotを選べる。
        try #require(tab.store.agentKind.rawValue == "copilot", "AgentBookの候補からCopilotを選べない")
        #expect(tab.store.agentKind.displayName.contains("Copilot"))

        await book.connect(tab.id)
        try #require(tab.store.isConnected)
        let session = try #require(backend)
        let input = "作業先を確認して"
        let answer = "作業先を確認しました"
        await tab.store.send([.text(input)])
        finishTurn(session, answer: answer, id: "first-answer")

        // CP-F-001 基準：選択した作業先でCopilotに接続し、そのタブに依頼と回答が載る。
        #expect(session.kind == tab.store.agentKind)
        #expect(session.directories == [directory])
        try #require(await testEventually { tab.store.exchanges.first?.status == .completed })
        #expect(book.selectedTabID == tab.id)
        #expect(tab.store.exchanges.first?.input == [.text(input)])
        #expect(tab.store.exchanges.first?.answers.first?.agentBookText == answer)
        // 未検証：実CLIへの接続と、操作画面でのタブの表示。
    }

    // CP-F-003：回答後に続けて質問すると、以前のやり取りを残して同じ会話の次のページに質問と回答が追加される。
    @Test(.timeLimit(.minutes(1)))
    func appendsFollowUpExchangeToNextPage() async throws {
        let kind = try #require(AgentKind(rawValue: "copilot"), "Copilotが会話の種類に未登録")
        let directory = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let database = try makeContainer(directory: directory)
        let backend = TestAgentSession(kind: kind)
        let runtime = AgentRuntime(makeAdapter: { _ in backend })
        let book = AgentBookStore(context: database.mainContext, kind: kind, runtime: runtime, notify: { _ in })
        defer { book.disconnect() }
        let tab = book.selectedTab
        await book.connect(tab.id)
        try #require(tab.store.isConnected)
        let sessionID = try #require(runtime.list().first?.id)
        let conversationID = "copilot-conversation"
        backend.emit(.conversationIDChanged(conversationID))

        await tab.store.send([.text("最初の質問")])
        finishTurn(backend, answer: "最初の回答", id: "first-answer")
        try #require(await testEventually { tab.store.exchanges.last?.status == .completed && !tab.store.isBusy })
        let layout = AgentBookPageLayout()
        let viewport = CGSize(width: 800, height: 450)
        layout.update(tab.store.exchanges, agentName: kind.displayName)
        layout.prepare(viewport: viewport, colorScheme: .light)
        try #require(layout.pages.count == 1)

        await tab.store.send([.text("続きの質問")])
        finishTurn(backend, answer: "続きの回答", id: "second-answer")
        try #require(await testEventually {
            tab.store.exchanges.count == 2 && tab.store.exchanges.last?.status == .completed && !tab.store.isBusy
        })
        layout.update(tab.store.exchanges, agentName: kind.displayName)
        layout.prepare(viewport: viewport, colorScheme: .light)

        // CP-F-003 基準：同じタブと会話のまま、最初の依頼と回答を残して次のページに続きが載る。
        #expect(book.selectedTabID == tab.id)
        #expect(runtime.list().map(\.id) == [sessionID])
        #expect(tab.store.conversationID == conversationID)
        try #require(layout.pages.count == 2)
        #expect(layout.selectedPage == 1)
        #expect(layout.pages[0].prompts.first?.text.string.contains("最初の質問") == true)
        #expect(layout.pages[0].storage.string.contains("最初の回答"))
        #expect(layout.pages[1].prompts.first?.text.string.contains("続きの質問") == true)
        #expect(layout.pages[1].storage.string.contains("続きの回答"))
    }

    @Test
    func keepsCopilotSelectionLocal() throws {
        let database = try makeContainer(directory: FileManager.default.temporaryDirectory.standardizedFileURL.path)
        let remote = RemoteHost(name: "Remote", basePath: "/", hostname: "unused", user: "test", identityFile: "")
        database.mainContext.insert(remote)
        try database.mainContext.save()
        let book = AgentBookStore(context: database.mainContext, kind: .copilot, notify: { _ in })
        let servers = RemoteServerStore(connections: RemoteConnectionStore())
        defer { book.disconnect() }
        book.loadHosts()

        #expect(book.nextHost(in: book.selectedTabID, isConnected: { _ in true }) == nil)
        #expect(!book.changeHost(remote, in: book.selectedTabID, servers: servers))
        try #require(book.changeKind(.antigravity, in: book.selectedTabID))
        try #require(book.changeHost(remote, in: book.selectedTabID, servers: servers))
        #expect(!book.changeKind(.copilot, in: book.selectedTabID))
        book.selectNextKind(in: book.selectedTabID)
        #expect(book.selectedTab.store.agentKind == .codex)
    }

    // CP-F-004：別のタブに移っても元のタブで処理が続き、戻るとその会話の最新状態が表示される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func keepsConversationRunningAcrossTabSwitches() async throws {
        // 実行中に別タブへ移ってから元の会話に更新を届け、戻ったとき同じ会話にその更新が表示されることを確認する。
    }

    // CP-F-014：続けて複数回追送しても、最初の依頼と追送が送信順に同じページに残り、途中で完了扱いにならない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func keepsAdditionalInputsOnRunningExchangePage() async throws {
        // 追送の順序とページの所属を確認し、追送の受付だけでは実行中の表示が終わらないことを確認する。
    }

    // CP-F-022：前面の応答が止まっただけでは通知せず、依頼に紐づくバックグラウンド処理も含めて正常に完了した時点で1回だけ通知する。
    @Test(.disabled("未作成"))
    func notifiesOnceWhenBackgroundWorkCompletes() async throws {
        // Copilotアダプタに前面停止と実際の完了を別々に通知し、タブの完了通知が後者でだけ1回届くことを確認する。
    }

    // CP-F-023：依頼が失敗すると理由が分かり、正常完了の通知は出ない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func showsFailureWithoutSendingCompletionNotification() async throws {
        // 既存の偽セッションで依頼を失敗させ、失敗理由が分かり、完了バッジと完了通知が出ないことを確認する。
    }

    private func makeContainer(directory: String) throws -> ModelContainer {
        let container = try ModelContainer(for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container.mainContext.insert(LocalHost(name: "Local", basePath: directory))
        try container.mainContext.save()
        return container
    }

    private func finishTurn(_ session: TestAgentSession, answer: String, id: String) {
        session.emit(.output(.message(WhubAgent.AgentMessage(id: id, role: .answer, title: "回答",
                                                             content: .markdown(answer), status: .completed))))
        session.emit(.completed)
    }
}

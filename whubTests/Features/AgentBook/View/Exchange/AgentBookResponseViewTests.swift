import AppKit
import SwiftData
import SwiftUI
import Testing
import WhubCore
@testable import WhubAgent
@testable import whub

@Suite(.serialized) @MainActor
struct AgentBookResponseViewTests {
    // CP-F-025：許可範囲の選択肢を持つ承認要求では、提示された各選択肢に対応するアクションが並び、選んだオプションIDが返る。
    // CP-F-026：拒否オプションも選択肢として並び、選んだ拒否オプションIDが返る。
    @Test
    func approvalActionsExposeOptionsOrFallbackToBinaryApproval() {
        let scoped = WhubAgent.AgentRequest(
            id: "req-scoped",
            kind: .approval(WhubAgent.AgentApprovalRequest(
                reason: "Run shell command", command: "git status --short",
                directory: nil, changePreview: nil, permissionsDescription: nil, details: nil,
                options: [
                    .init(id: "allow-once", label: "Allow once", isAllow: true),
                    .init(id: "allow-always", label: "Allow always", isAllow: true),
                    .init(id: "reject-once", label: "Reject once", isAllow: false),
                ]
            ))
        )
        let scopedActions = AgentBookResponseView.approvalActions(for: scoped)
        // CP-F-025/026 基準：提示された選択肢ごとにタイトルと .approvalOption(id:) が対応する。
        #expect(scopedActions.map(\.title) == ["Allow once", "Allow always", "Reject once"])
        #expect(scopedActions.map(\.response) == [
            .approvalOption(id: "allow-once"),
            .approvalOption(id: "allow-always"),
            .approvalOption(id: "reject-once"),
        ])

        let binary = WhubAgent.AgentRequest(
            id: "req-binary",
            kind: .approval(WhubAgent.AgentApprovalRequest(
                reason: "Run command", command: "ls",
                directory: nil, changePreview: nil, permissionsDescription: nil, details: nil
            ))
        )
        let binaryActions = AgentBookResponseView.approvalActions(for: binary)
        // 既存互換基準：選択肢がない承認要求は従来の拒否・承認（.approval(allow:)）を維持する。
        #expect(binaryActions.map(\.title) == ["拒否", "承認"])
        #expect(binaryActions.map(\.response) == [.approval(allow: false), .approval(allow: true)])
        #expect(AgentBookResponseView.approvalResponse(for: scoped, allow: true) == .approvalOption(id: "allow-once"))
        #expect(AgentBookResponseView.approvalResponse(for: scoped, allow: false) == .approvalOption(id: "reject-once"))
    }

    // CP-F-028：辞退・キャンセル可能な質問要求では、キャンセルと辞退のアクションが用意され、非対応の要求には出ない。
    @Test
    func questionDismissActionsAppearOnlyWhenRequestAllowsDismiss() {
        let question = WhubAgent.AgentQuestion(id: "q1", prompt: "補足を入力してください", options: [], isSecret: false)
        let dismissible = WhubAgent.AgentRequest(id: "q-dismissible", kind: .questions([question]), allowsDismiss: true)
        let actions = AgentBookResponseView.questionDismissActions(for: dismissible)
        // CP-F-028 基準：辞退・キャンセル可能な質問要求にキャンセルと辞退のアクションが用意される。
        #expect(actions.map(\.title) == ["キャンセル", "辞退"])
        #expect(actions.map(\.response) == [.cancelQuestions, .declineQuestions])

        let fixed = WhubAgent.AgentRequest(id: "q-fixed", kind: .questions([question]), allowsDismiss: false)
        // 既存互換基準：非対応の質問要求では辞退・キャンセルのアクションを出さない。
        #expect(AgentBookResponseView.questionDismissActions(for: fixed).isEmpty)
        let cancelOnly = WhubAgent.AgentRequest(
            id: "q-cancellable", kind: .questions([question]), allowsQuestionCancel: true
        )
        #expect(AgentBookResponseView.questionDismissActions(for: cancelOnly).map(\.id) == ["cancel"])
    }

    // APPR-F-001：承認要求の到来時と解決時に他ペインの現在フォーカスを移動せず、ウィンドウ全体の修飾キーなし Enter・Esc を横取りしない。
    @Test(.timeLimit(.minutes(1)))
    func approvalDoesNotStealFocusOrInterceptPlainEnterAndEsc() async throws {
        let backend = TestAgentSession()
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text("work")])

        let (window, host, otherEditor) = try makeExchangeWindow(store: store)
        defer { host.removeFromSuperview(); window.close() }
        window.makeFirstResponder(otherEditor)

        let approval = WhubAgent.AgentRequest(
            id: "req-no-steal",
            kind: .approval(.init(reason: "Run", command: "ls", directory: nil,
                                  changePreview: nil, permissionsDescription: nil, details: nil))
        )
        backend.emit(.output(.request(approval)))
        try #require(await testEventually {
            host.layoutSubtreeIfNeeded()
            return store.exchanges.last?.pendingRequests.first?.id == "req-no-steal"
        })
        await Task.yield()

        // APPR-F-001 基準：承認要求の到来で他ペインのフォーカスが奪われず、素の Enter・Esc も横取りされない。
        #expect(window.firstResponder === otherEditor)
        for keyCode: UInt16 in [36, 76, 53] {
            NSApplication.shared.sendEvent(try plainKeyEvent(window: window, keyCode: keyCode))
        }
        #expect(backend.responses.isEmpty)

        var resolved = approval
        resolved.outcome = .accepted
        backend.emit(.output(.request(resolved)))
        try #require(await testEventually { store.exchanges.last?.pendingRequests.isEmpty == true })
        await Task.yield()
        // APPR-F-001 基準：承認解決後も AgentBook 入力欄へフォーカスを奪わない。
        #expect(window.firstResponder === otherEditor)
    }

    // APPR-F-004：質問要求では、すべての質問の回答が埋まっている場合のみ ⇧⌘↩ で回答を送信でき、未入力がある場合は ⇧⌘↩ では送信せず View ボタン操作のみで扱う。
    @Test(.timeLimit(.minutes(1)))
    func questionShortcutSubmitsOnlyWhenAllAnswersAreFilled() async throws {
        let context = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        var sent: [(String, WhubAgent.AgentResponse)] = []
        let backend = TestAgentSession()
        backend.respondAction = { sent.append(($0, $1)) }
        let book = AgentBookStore(context: context.mainContext, runtime: AgentRuntime(makeAdapter: { _ in backend }), notify: { _ in })
        defer { book.disconnect() }
        await book.selectedTab.store.connect(directory: "/project")
        await book.selectedTab.store.send([.text("ask")])

        let request = WhubAgent.AgentRequest(
            id: "req-questions",
            kind: .questions([
                .init(id: "q1", prompt: "First", options: [.init(label: "A", description: "")], isSecret: false),
                .init(id: "q2", prompt: "Second", options: [], isSecret: false),
            ])
        )
        backend.emit(.output(.request(request)))
        try #require(await testEventually { book.activePendingRequest?.request.id == "req-questions" })

        // APPR-F-004 基準：未回答・一部未回答では ⇧⌘↩（送信）も ⇧⌘⌫（拒否）も送信しない。
        #expect(!book.canSubmitActiveRequest && !book.canRejectActiveApproval)
        #expect(await book.submitActiveRequest() == false)
        book.setQuestionAnswer("A", for: "q1", requestID: "req-questions")
        book.setQuestionAnswer("   ", for: "q2", requestID: "req-questions")
        #expect(!book.canSubmitActiveRequest)
        #expect(await book.submitActiveRequest() == false)
        #expect(await book.rejectActiveApproval() == false)
        #expect(sent.isEmpty)

        // APPR-F-004 基準：すべての質問が埋まった場合のみ ⇧⌘↩ で回答を送信する。
        book.setQuestionAnswer("B", for: "q2", requestID: "req-questions")
        #expect(book.canSubmitActiveRequest && !book.canRejectActiveApproval)
        #expect(await book.submitActiveRequest() == true)
        #expect(sent.count == 1 && sent.first?.0 == "req-questions")
        #expect(sent.first?.1 == .answers(["q1": "A", "q2": "B"]))
    }

    private func makeExchangeWindow(store: AgentStore) throws -> (TabTestWindow, NSView, NSTextView) {
        let focus = AgentBookFocus()
        var spread = 0
        let window = TabTestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let otherEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let agentInput = NSTextView(frame: NSRect(x: 0, y: 40, width: 100, height: 40))
        focus.inputView = agentInput
        let connections = RemoteConnectionStore()
        let host = NSHostingView(rootView: AgentBookExchangeView(
            store: store, agentName: "Codex",
            spread: Binding(get: { spread }, set: { spread = $0 }),
            pageCountChanged: { _ in }, focus: focus
        ).environmentObject(FeaturePageStore()).environmentObject(FilesStore())
            .environmentObject(connections).environmentObject(RemoteServerStore(connections: connections)))
        let content = try #require(window.contentView)
        host.frame = content.bounds
        content.addSubview(host)
        content.addSubview(otherEditor)
        content.addSubview(agentInput)
        return (window, host, otherEditor)
    }

    private func plainKeyEvent(window: NSWindow, keyCode: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        ))
    }
}

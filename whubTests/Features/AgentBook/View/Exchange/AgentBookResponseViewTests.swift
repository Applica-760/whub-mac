import AppKit
import SwiftUI
import Testing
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
    }

    // CP-F-025/026 境界条件：許可範囲付きの承認欄でReturn/Escを押すと、最初の許可・拒否オプションIDが送られる。
    @Test(.timeLimit(.minutes(1)))
    func approvalKeysSendSelectedOptionIDWhenOptionsExist() async throws {
        let window = TabTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sessionActivity = RetainedPageActivity()
        let featureActivity = RetainedPageActivity()
        sessionActivity.setActive(true)
        featureActivity.setActive(true)
        let request = WhubAgent.AgentRequest(
            id: "req-keys",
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
        var sent: [WhubAgent.AgentResponse] = []
        let host = NSHostingView(rootView: AgentBookRequestEntryView(
            request: request, pageSize: CGSize(width: 700, height: 500), contentBottom: 60, scale: 1,
            sessionActivity: sessionActivity, featureActivity: featureActivity
        ) { _, response in sent.append(response) })
        let content = try #require(window.contentView)
        host.frame = content.bounds
        content.addSubview(host)
        defer {
            host.removeFromSuperview()
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        await Task.yield()

        for keyCode: UInt16 in [36, 53] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
            ))
            NSApplication.shared.sendEvent(event)
        }
        // CP-F-025/026 基準：Return で最初の許可オプション、Esc で最初の拒否オプションが送られる。
        #expect(sent == [.approvalOption(id: "allow-once"), .approvalOption(id: "reject-once")])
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
}

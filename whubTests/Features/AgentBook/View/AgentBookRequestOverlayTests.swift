import AppKit
import Foundation
import SwiftData
import SwiftUI
import Testing
import WhubCore
@testable import WhubAgent
@testable import whub

// 未作成：APPR-F-007 のカードからのクリック応答経路。
// 実機確認：画面隅への表示・フォーカス非奪取・入力欄クリック時の文字入力（APPR-F-007）、
// ⇧⌘↩・⇧⌘⌫ での応答と別アプリのキー操作が妨げられないこと（APPR-F-008）。
@Suite(.serialized) @MainActor
struct AgentBookRequestOverlayTests {
    // APPR-F-005：Whub アクティブかつ右ペイン表示中に未処理の承認・質問要求があるとき、該当する AgentBookTabButton タブ番号に紐づく吹き出しへ AgentBookResponseView を自動表示し、表示時にフォーカスを奪わず送信元タブを識別して応答できる。
    @Test(.timeLimit(.minutes(1)))
    func tabBubbleShowsSourceTabAndRespondsWithoutStealingFocus() async throws {
        let harness = try await makeBookHarness(tabCount: 2)
        defer { harness.cleanup() }
        let otherEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        harness.contentView.addSubview(otherEditor)
        try #require(await testEventually {
            harness.host.layoutSubtreeIfNeeded()
            return Self.findEditableTextView(in: harness.host) != nil
        })
        await Task.yield()
        harness.window.makeFirstResponder(otherEditor)
        try #require(harness.window.firstResponder === otherEditor)

        let command = "git diff --stat"
        let approval = WhubAgent.AgentRequest(
            id: "req-bg-approval",
            kind: .approval(.init(reason: "Confirm diff", command: command, directory: "/project",
                                  changePreview: nil, permissionsDescription: nil, details: nil))
        )
        harness.backends[1].emit(.output(.request(approval)))
        try #require(await testEventually {
            harness.host.layoutSubtreeIfNeeded()
            let texts = AgentBookTestHelpers.renderedTexts(in: harness.host)
            return harness.book.activePendingRequest?.request.id == "req-bg-approval"
                && texts.contains(command)
        })
        await Task.yield()

        let texts = AgentBookTestHelpers.renderedTexts(in: harness.host)
        let pending = try #require(harness.book.activePendingRequest)
        let expectedSource = AgentBookRequestCardView.sourceTitle(for: pending)

        // APPR-F-005 基準：非選択タブの要求が吹き出しに表示され、送信元タブと要求内容が読め、他ペインのフォーカスを奪わない。
        #expect(harness.window.firstResponder === otherEditor)
        #expect(expectedSource == "Codex 2")
        #expect(texts.contains(command))

        // APPR-F-005 基準：吹き出しの対象要求へ応答すると、該当タブのセッションへ送信される。
        await harness.book.respond(to: pending, with: .approval(allow: true))
        #expect(harness.sentByTab[1].count == 1 && harness.sentByTab[1].first?.0 == "req-bg-approval")
        #expect(harness.sentByTab[1].first?.1 == .approval(allow: true))
    }

    // APPR-F-006：選択中タブの最新ページに本文上の承認・質問カードが表示されている間は、同じ要求に対する吹き出しを重複表示しない。
    @Test(.timeLimit(.minutes(1)))
    func tabBubbleDoesNotDuplicateSelectedTabInlineRequestOnLatestPage() async throws {
        let harness = try await makeBookHarness(tabCount: 2)
        defer { harness.cleanup() }

        let selectedReq = WhubAgent.AgentRequest(
            id: "req-selected",
            kind: .approval(.init(reason: "Selected", command: "ls-unique-selected", directory: nil,
                                  changePreview: nil, permissionsDescription: nil, details: nil))
        )
        let backgroundReq = WhubAgent.AgentRequest(
            id: "req-background",
            kind: .approval(.init(reason: "Background", command: "pwd-unique-bg", directory: nil,
                                  changePreview: nil, permissionsDescription: nil, details: nil))
        )

        harness.backends[0].emit(.output(.request(selectedReq)))
        try #require(await testEventually {
            harness.host.layoutSubtreeIfNeeded()
            return harness.book.activePendingRequest?.request.id == "req-selected"
                && AgentBookTestHelpers.renderedTexts(in: harness.host).contains("ls-unique-selected")
        })
        await Task.yield()

        // APPR-F-006 基準：選択中タブの最新ページ表示中は吹き出しを重複表示しない。
        let pendingSelected = try #require(harness.book.activePendingRequest)
        let selectedSource = AgentBookRequestCardView.sourceTitle(for: pendingSelected)
        #expect(AgentBookRequestOverlayPresentation.bubbleRequest(
            active: pendingSelected, selectedTabID: harness.book.selectedTabID, isLatestPageVisible: true
        ) == nil)
        #expect(!AgentBookTestHelpers.renderedTexts(in: harness.host).contains(selectedSource))

        // APPR-F-006 基準：選択中タブでも過去ページ閲覧中は吹き出しを表示対象とする。
        #expect(AgentBookRequestOverlayPresentation.bubbleRequest(
            active: pendingSelected, selectedTabID: harness.book.selectedTabID, isLatestPageVisible: false
        )?.request.id == "req-selected")

        // APPR-F-006 基準：選択中タブの要求解消後は、非選択タブの待機要求の吹き出しが表示される。
        harness.backends[1].emit(.output(.request(backgroundReq)))
        try #require(await testEventually { harness.book.pendingRequests.count == 2 })
        var resolvedSelected = selectedReq
        resolvedSelected.outcome = .accepted
        harness.backends[0].emit(.output(.request(resolvedSelected)))
        try #require(await testEventually {
            harness.host.layoutSubtreeIfNeeded()
            let texts = AgentBookTestHelpers.renderedTexts(in: harness.host)
            return harness.book.activePendingRequest?.request.id == "req-background"
                && texts.contains("pwd-unique-bg")
        })
    }

    // APPR-N-001：AgentBookTabButton に紐づく吹き出しは、AgentBookInputView（入力欄）と重なって文字入力を妨げない位置に配置される。
    @Test(.timeLimit(.minutes(1)))
    func tabBubbleStaysAboveInputViewWithoutOverlap() async throws {
        let harness = try await makeBookHarness(tabCount: 2)
        defer { harness.cleanup() }

        let command = "echo layout-check"
        let approval = WhubAgent.AgentRequest(
            id: "req-layout",
            kind: .approval(.init(reason: "Check layout", command: command, directory: "/project",
                                  changePreview: nil, permissionsDescription: nil, details: nil))
        )
        harness.backends[1].emit(.output(.request(approval)))
        try #require(await testEventually {
            harness.host.layoutSubtreeIfNeeded()
            return Self.findAccessibleElement(containing: command, in: harness.host) != nil
                && Self.findEditableTextView(in: harness.host) != nil
        })

        let bubbleContent = try #require(Self.findAccessibleElement(containing: command, in: harness.host))
        let inputEditor = try #require(Self.findEditableTextView(in: harness.host))
        let bubbleRect = bubbleContent.accessibilityFrame()
        let inputRect = harness.window.convertToScreen(inputEditor.convert(inputEditor.bounds, to: nil))

        // APPR-N-001 基準：吹き出しと入力欄が重ならず、吹き出しが入力欄より上側に配置される。
        #expect(!bubbleRect.isEmpty && !inputRect.isEmpty)
        #expect(!bubbleRect.intersects(inputRect))
        #expect(bubbleRect.minY > inputRect.maxY)
    }

    // APPR-F-007：別アプリ操作中または右ペイン非表示中は未処理要求を浮動パネルの表示対象にし、未処理要求がなければ表示しない。
    // APPR-F-008：浮動パネルで案内するアプリ内ショートカットは Whub アクティブ時に限る。
    @Test(arguments: [true, false], [true, false])
    func floatingPanelPresentationFollowsRequestAndVisibility(
        isAppActive: Bool, isRightPaneVisible: Bool
    ) throws {
        // APPR-F-007 基準：未処理要求がなければ、操作中のアプリや右ペインの状態にかかわらず表示しない。
        #expect(AgentBookRequestOverlayPresentation.floatingPanel(
            active: nil, isAppActive: isAppActive, isRightPaneVisible: isRightPaneVisible
        ) == nil)

        let pending = AgentBookPendingRequest(
            tabID: UUID(), tabIndex: 2, agentKind: .codex, purpose: nil,
            request: .init(id: "req-floating-panel", kind: .approval(.init(
                reason: "Confirm diff", command: "git diff", directory: nil,
                changePreview: nil, permissionsDescription: nil, details: nil
            )))
        )
        let presentation = AgentBookRequestOverlayPresentation.floatingPanel(
            active: pending, isAppActive: isAppActive, isRightPaneVisible: isRightPaneVisible
        )

        if isAppActive && isRightPaneVisible {
            // APPR-F-007 基準：Whub 内で右ペインが表示されている間は浮動パネルを出さない。
            #expect(presentation == nil)
        } else {
            let panel = try #require(presentation)
            // APPR-F-007 基準：浮動パネルは未処理要求を送信元タブごと引き継ぐ。
            #expect(panel.pending == pending)
            // APPR-F-008 基準：別アプリ操作中はショートカットを表示しない。
            #expect(panel.showsShortcutHints == isAppActive)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func floatingPanelShowsPendingApprovalWithoutBecomingKey() async throws {
        let harness = try await makeBookHarness(tabCount: 2)
        defer { harness.cleanup() }
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = AgentBookRequestPanelController()
        defer { controller.hide() }
        controller.update(nil, store: harness.book)

        let presentationHost = NSHostingView(rootView: AgentBookRequestPanelPresentation(isRightPaneVisible: true)
            .environmentObject(harness.book))
        presentationHost.frame = harness.contentView.bounds
        harness.contentView.addSubview(presentationHost)
        for visible in [false, true, false, true] {
            presentationHost.rootView = AgentBookRequestPanelPresentation(isRightPaneVisible: visible)
                .environmentObject(harness.book)
            presentationHost.layoutSubtreeIfNeeded()
        }
        presentationHost.removeFromSuperview()
        // 未表示の初期化や View 再評価では NSPanel を生成しない。
        #expect(NSApp.windows.compactMap { $0 as? NSPanel }.filter {
            !existingWindows.contains(ObjectIdentifier($0))
        }.isEmpty)

        let command = "git diff --name-only"
        harness.backends[1].emit(.output(.request(.init(
            id: "req-panel-content", kind: .approval(.init(
                reason: "Confirm diff", command: command, directory: nil,
                changePreview: nil, permissionsDescription: nil, details: nil
            ))
        ))))
        try #require(await testEventually { harness.book.activePendingRequest != nil })
        controller.update(AgentBookRequestOverlayPresentation.floatingPanel(
            active: harness.book.activePendingRequest, isAppActive: false, isRightPaneVisible: true
        ), store: harness.book)

        let panel = try #require(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
        })
        let content = try #require(panel.contentView)
        // APPR-F-007 基準：保留中の承認内容を非アクティブ浮動パネルで提示する。
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.isFloatingPanel)
        #expect(panel.becomesKeyOnlyIfNeeded)
        #expect(!panel.isKeyWindow)
        let screen = try #require(panel.screen)
        // APPR-F-007 基準：画面の作業領域の右下から余白を空けて表示する。
        #expect(abs(panel.frame.maxX - (screen.visibleFrame.maxX - 16)) < 1)
        #expect(abs(panel.frame.minY - (screen.visibleFrame.minY + 16)) < 1)
        try #require(await testEventually {
            content.layoutSubtreeIfNeeded()
            return AgentBookTestHelpers.renderedTexts(in: content).contains(command)
        })

        controller.update(nil, store: harness.book)
        #expect(!panel.isVisible)
    }

    private struct BookHarness {
        let book: AgentBookStore
        let backends: [TestAgentSession]
        let recorder: ResponseRecorder
        let window: TabTestWindow
        let contentView: NSView
        let host: NSView

        var sentByTab: [[(String, WhubAgent.AgentResponse)]] { recorder.sentByTab }

        @MainActor
        func cleanup() {
            host.removeFromSuperview()
            window.close()
            book.disconnect()
        }
    }

    private func makeBookHarness(tabCount: Int) async throws -> BookHarness {
        let container = try AgentBookTestHelpers.workspaceContainer()
        var backends: [TestAgentSession] = []
        let recorder = ResponseRecorder()
        let book = AgentBookStore(context: container.mainContext, runtime: AgentRuntime(makeAdapter: { _ in
            let index = backends.count
            recorder.ensureSlot(index)
            let session = TestAgentSession()
            session.respondAction = { recorder.record(index: index, id: $0, response: $1) }
            backends.append(session)
            return session
        }), notify: { _ in })
        for _ in 1..<tabCount { book.add() }
        book.select(book.tabs[0].id)

        let connections = RemoteConnectionStore()
        let servers = RemoteServerStore(connections: connections)
        let host = NSHostingView(rootView: AgentBookView()
            .environmentObject(book)
            .environmentObject(FeaturePageStore())
            .environmentObject(FilesStore())
            .environmentObject(connections)
            .environmentObject(servers))
        let window = TabTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 800),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let contentView = try #require(window.contentView)
        host.frame = contentView.bounds
        contentView.addSubview(host)

        for tab in book.tabs {
            await tab.store.connect(directory: "/project")
            await tab.store.send([.text("work")])
        }
        host.layoutSubtreeIfNeeded()
        return BookHarness(
            book: book, backends: backends, recorder: recorder,
            window: window, contentView: contentView, host: host
        )
    }

    private final class ResponseRecorder {
        var sentByTab: [[(String, WhubAgent.AgentResponse)]] = []

        func ensureSlot(_ index: Int) {
            while sentByTab.count <= index { sentByTab.append([]) }
        }

        func record(index: Int, id: String, response: WhubAgent.AgentResponse) {
            ensureSlot(index)
            sentByTab[index].append((id, response))
        }
    }

    private static func findAccessibleElement(
        containing text: String, in root: AnyObject
    ) -> (any NSAccessibilityProtocol)? {
        var visited = Set<ObjectIdentifier>()
        func search(_ element: AnyObject) -> (any NSAccessibilityProtocol)? {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return nil }
            if let accessibility = element as? any NSAccessibilityProtocol {
                if let value = accessibility.accessibilityValue() as? String, value.contains(text) {
                    return accessibility
                }
                for child in accessibility.accessibilityChildren() ?? [] {
                    if let found = search(child as AnyObject) { return found }
                }
            }
            if let nsView = element as? NSView {
                for subview in nsView.subviews {
                    if let found = search(subview) { return found }
                }
            }
            return nil
        }
        return search(root)
    }

    private static func findEditableTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable {
            return textView
        }
        for subview in view.subviews {
            if let found = findEditableTextView(in: subview) { return found }
        }
        return nil
    }
}

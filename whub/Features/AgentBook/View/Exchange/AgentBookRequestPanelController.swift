import AppKit
import Combine
import SwiftUI
import WhubAgent

struct AgentBookRequestPanelPresentation: View {
    @EnvironmentObject private var store: AgentBookStore
    let isRightPaneVisible: Bool
    @State private var isAppActive = NSApp.isActive
    @StateObject private var controller = AgentBookRequestPanelController()

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                isAppActive = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                isAppActive = false
            }
            .onChange(of: presentation, initial: true) { _, presentation in
                controller.update(presentation, store: store)
            }
            .onDisappear { controller.hide() }
    }

    private var presentation: AgentBookRequestOverlayPresentation.FloatingPanel? {
        AgentBookRequestOverlayPresentation.floatingPanel(
            active: store.activePendingRequest, isAppActive: isAppActive, isRightPaneVisible: isRightPaneVisible
        )
    }
}

@MainActor
final class AgentBookRequestPanelController: ObservableObject {
    private var panel: RequestPanel?

    private func makePanelIfNeeded() -> RequestPanel {
        if let panel { return panel }
        let created = RequestPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        created.isFloatingPanel = true
        created.level = .floating
        created.becomesKeyOnlyIfNeeded = true
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isExcludedFromWindowsMenu = true
        panel = created
        return created
    }

    func update(_ presentation: AgentBookRequestOverlayPresentation.FloatingPanel?, store: AgentBookStore) {
        guard let presentation else {
            hide()
            return
        }
        let panel = makePanelIfNeeded()
        panel.store = store
        let content = RequestPanelContent(presentation: presentation, store: store)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: AgentBookResponseView.cardWidth)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                self?.resize(to: size)
            }

        if let host = panel.contentView as? NSHostingView<AnyView> {
            host.rootView = AnyView(content)
        } else {
            panel.contentView = NSHostingView(rootView: AnyView(content))
        }
        if !panel.isVisible, let size = panel.contentView?.fittingSize, resize(to: size) {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    @discardableResult
    private func resize(to size: CGSize) -> Bool {
        guard let panel, size.width > 0, size.height > 0,
              let screen = panel.screen ?? NSScreen.main else { return false }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(
            x: visible.maxX - size.width - 16, y: visible.minY + 16,
            width: size.width, height: size.height
        ), display: panel.isVisible)
        return true
    }
}

private final class RequestPanel: NSPanel {
    weak var store: AgentBookStore?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard NSApp.isActive, let store,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift] else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "\r" where store.canSubmitActiveRequest:
            Task { await store.submitActiveRequest() }
        case "\u{7f}" where store.canRejectActiveApproval:
            Task { await store.rejectActiveApproval() }
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

private struct RequestPanelContent: View {
    let presentation: AgentBookRequestOverlayPresentation.FloatingPanel
    @ObservedObject var store: AgentBookStore

    var body: some View {
        let pending = presentation.pending
        AgentBookRequestCardView(
            pending: pending,
            totalCount: store.pendingRequests.count,
            isResponding: store.isResponding(to: pending),
            showsShortcutHints: presentation.showsShortcutHints,
            answers: Binding(
                get: { store.questionAnswers(for: pending.request.id) },
                set: { store.setQuestionAnswers($0, for: pending.request.id) }
            ),
            onRespond: { response in
                Task { await store.respond(to: pending, with: response) }
            }
        )
    }
}

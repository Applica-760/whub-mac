import Combine
import SwiftTerm
import SwiftUI
import SwiftData
import MetalKit

private struct ToggleTerminalKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var toggleTerminal: (() -> Void)? {
        get { self[ToggleTerminalKey.self] }
        set { self[ToggleTerminalKey.self] = newValue }
    }
}

struct TerminalSplitView<Content: View>: View {
    @Environment(\.modelContext) private var context
    @State private var terminal: TerminalStore?
    @State private var showsTerminal = false
    @ViewBuilder var content: Content

    var body: some View {
        TerminalPaneSplitView(showsBottom: showsTerminal, bottomMinimumHeight: 150) {
            content
        } bottom: {
            if let store = terminal {
                TerminalView(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(minHeight: 150)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .background(TabPaneFocusView(focus: store.panelFocus, activatesOnClick: false))
            }
        }
        .focusedSceneValue(\.toggleTerminal, {
            if terminal == nil { terminal = TerminalStore(context: context) }
            if let terminal { showsTerminal = terminal.togglePanel(isVisible: showsTerminal) }
        })
    }
}

private struct TerminalPaneSplitView<Top: View, Bottom: View>: NSViewControllerRepresentable {
    let showsBottom: Bool
    let bottomMinimumHeight: CGFloat
    @ViewBuilder let top: Top
    @ViewBuilder let bottom: Bottom

    func makeNSViewController(context: Context) -> Controller { Controller() }

    func updateNSViewController(_ controller: Controller, context: Context) {
        controller.top.rootView = AnyView(top.environment(\.self, context.environment))
        controller.bottom.rootView = AnyView(bottom.environment(\.self, context.environment))
        controller.bottomItem.minimumThickness = bottomMinimumHeight
        if showsBottom && !controller.splitViewItems.contains(controller.bottomItem) {
            controller.addSplitViewItem(controller.bottomItem)
            controller.splitView.layoutSubtreeIfNeeded()
            controller.splitView.setPosition(
                controller.splitView.bounds.height - controller.bottomHeight - controller.splitView.dividerThickness,
                ofDividerAt: 0
            )
        } else if !showsBottom && controller.splitViewItems.contains(controller.bottomItem) {
            controller.bottomHeight = controller.bottom.view.frame.height
            controller.removeSplitViewItem(controller.bottomItem)
        }
    }

    final class Controller: NSSplitViewController {
        let top = NSHostingController(rootView: AnyView(EmptyView()))
        let bottom = NSHostingController(rootView: AnyView(EmptyView()))
        lazy var bottomItem = NSSplitViewItem(viewController: bottom)
        var bottomHeight: CGFloat = 240

        override func loadView() {
            let split = NSSplitView()
            split.isVertical = false
            split.dividerStyle = .thin
            splitView = split
            view = split
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            addSplitViewItem(NSSplitViewItem(viewController: top))
        }
    }

}

struct TerminalView: View {
    @Environment(\.isRetainedPageActive) private var isActive
    @State private var tabFocus = TabPaneFocus()
    @StateObject private var store: TerminalStore
    @State private var pendingCloseID: TerminalSession.ID?

    init(store: @autoclosure @escaping () -> TerminalStore) {
        _store = StateObject(wrappedValue: store())
    }

    var body: some View {
        WidgetFrame {
            VStack(spacing: 0) {
                LocalTerminalView(terminal: store.selectedSession.terminal)
                    .id(store.selectedSession.id)
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .padding(6)
                RoundTabButtons(tabs: store.sessions, selection: store.selectedSessionID) { session, number, isSelected in
                    Button { select(session.id) } label: {
                        Text("\(number)")
                            .font(.system(size: isSelected ? 18 : 10, weight: .regular).monospacedDigit())
                            .frame(width: isSelected ? 32 : 24, height: isSelected ? 32 : 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Term \(number)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .help("Term \(number)")
                } overflow: { range in
                    Menu {
                        ForEach(Array(range), id: \.self) { index in
                            Button("Term \(index + 1)") { select(store.sessions[index].id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 16)
                    .opacity(range.isEmpty ? 0 : 1)
                    .allowsHitTesting(!range.isEmpty)
                    .accessibilityHidden(range.isEmpty)
                    .accessibilityLabel("隠れたターミナルを選択")
                }
                .frame(maxWidth: 232)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 6)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .background(TabPaneFocusView(focus: tabFocus))
        .modifier(CreateTab(create: store.add, isShortcutTarget: { window in
            pendingCloseID == nil && tabFocus.contains(window)
        }))
        .background(TabBarShortcuts(
            ids: store.sessions.map(\.id), selection: store.selectedSessionID,
            select: select, close: requestClose, canClose: { _ in true },
            isShortcutTarget: { window in
                pendingCloseID == nil && tabFocus.contains(window)
            }
        ))
        .alert("実行中のコマンドがあります", isPresented: Binding(
            get: { pendingCloseID != nil },
            set: { if !$0 { pendingCloseID = nil } }
        )) {
            Button("タブを閉じる", role: .destructive) {
                if let pendingCloseID { store.remove(pendingCloseID) }
                pendingCloseID = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("キャンセル", role: .cancel) { pendingCloseID = nil }
        } message: {
            Text("このターミナルタブを閉じると、実行中のコマンドが中断されます。")
        }
        .onChange(of: store.selectedSessionID, initial: true) { _, _ in
            focusTerminal()
        }
        .onChange(of: isActive) { _, active in
            if active { focusTerminal(preservingOtherPane: true) }
        }
    }

    private func select(_ id: TerminalSession.ID) {
        tabFocus.activate()
        store.select(id)
        focusTerminal()
    }

    private func focusTerminal(preservingOtherPane: Bool = false) {
        guard isActive else { return }
        DispatchQueue.main.async {
            let terminal = store.selectedSession.terminal
            guard !terminal.isHiddenOrHasHiddenAncestor, terminal.window?.isKeyWindow == true else { return }
            if preservingOtherPane, let window = terminal.window,
               let responder = window.firstResponder as? NSView,
               !responder.isHiddenOrHasHiddenAncestor, !tabFocus.contains(window) { return }
            terminal.window?.makeFirstResponder(terminal)
        }
    }

    private func requestClose(_ id: TerminalSession.ID) {
        guard let session = store.sessions.first(where: { $0.id == id }) else { return }
        tabFocus.activate()
        if session.hasRunningCommand {
            pendingCloseID = id
        } else {
            store.remove(id)
        }
    }
}

struct LocalTerminalView: NSViewRepresentable {
    @Environment(\.isRetainedPageActive) private var isActive
    @Environment(\.retainedPageActivity) private var activity
    let terminal: LocalProcessTerminalView

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        return terminal
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ terminal: LocalProcessTerminalView, context: Context) {
        context.coordinator.subscription = activity?.isActive.sink { [weak terminal] active in
            if let terminal { Coordinator.setRendering(terminal, active: active) }
        }
        Coordinator.setRendering(terminal, active: activity?.isActive.value ?? isActive)
    }

    static func dismantleNSView(_ terminal: LocalProcessTerminalView, coordinator: Coordinator) {
        coordinator.subscription = nil
        Coordinator.setRendering(terminal, active: false)
    }

    final class Coordinator {
        var subscription: AnyCancellable?

        static func setRendering(_ terminal: LocalProcessTerminalView, active: Bool) {
            for renderer in terminal.subviews.compactMap({ $0 as? MTKView }) {
                guard renderer.enableSetNeedsDisplay != active else { continue }
                renderer.enableSetNeedsDisplay = active
                if active { renderer.setNeedsDisplay(renderer.bounds) }
            }
        }
    }
}

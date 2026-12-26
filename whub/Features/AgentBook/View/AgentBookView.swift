import AppKit
import Combine
import SwiftUI
import WhubCore

struct AgentBookView: View {
    @EnvironmentObject private var store: AgentBookStore
    @EnvironmentObject private var connections: RemoteConnectionStore
    @State private var tabFocus = TabPaneFocus()
    @State private var pendingCloseID: AgentBookTabStore.ID?
    @Environment(\.retainedPageActivity) private var featureActivity

    var body: some View {
        RetainedPageContainer(selection: store.selectedTabID, availablePages: store.tabs.map(\.id)) { id in
            if let tab = store.tabs.first(where: { $0.id == id }) {
                AgentBookTabView(bookStore: store, store: tab.store, tab: tab,
                                 featureActivity: featureActivity, select: select)
            }
        }
        .background(TabPaneFocusView(focus: tabFocus))
        .modifier(CreateTab(create: store.add, isShortcutTarget: { window in
            pendingCloseID == nil && tabFocus.contains(window)
        }))
        .background(TabBarShortcuts(
            ids: store.tabs.map(\.id), selection: store.selectedTabID,
            select: select, close: requestClose,
            canClose: { _ in true },
            isShortcutTarget: { window in pendingCloseID == nil && tabFocus.contains(window) },
            handlesNumberKeys: false
        ))
        .onChange(of: connections.states) { previous, states in
            for (hostID, state) in states where state == .connected && previous[hostID] != .connected {
                Task { await store.reconnectTabs(for: hostID) }
            }
        }
        .alert("このタブを閉じますか？", isPresented: Binding(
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
            Text(store.tabs.first { $0.id == pendingCloseID }?.store.target.disconnectMessage
                 ?? "このタブを閉じます。")
        }
    }

    private func select(_ id: AgentBookTabStore.ID) {
        tabFocus.activate()
        store.select(id)
    }

    private func requestClose(_ id: AgentBookTabStore.ID) {
        guard store.tabs.contains(where: { $0.id == id }) else { return }
        tabFocus.activate()
        pendingCloseID = id
    }
}

struct AgentBookTabMenu: View {
    @ObservedObject var store: AgentBookStore
    let isActive: Bool
    var isShortcutTarget: () -> Bool = { true }

    var body: some View {
        TabNumberMenu(ids: store.tabs.map(\.id), isActive: isActive,
                      isShortcutTarget: isShortcutTarget,
                      title: { "AgentBook \($0)" }, select: store.select)
    }
}

struct AgentBookRequestMenu: View {
    @ObservedObject var store: AgentBookStore
    let isActive: Bool

    var body: some View {
        Button("承認・回答を送信") {
            Task { _ = await store.submitActiveRequest() }
        }
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .disabled(!isActive || !store.canSubmitActiveRequest)
        Button("承認を拒否") {
            Task { _ = await store.rejectActiveApproval() }
        }
        .keyboardShortcut(.delete, modifiers: [.command, .shift])
        .disabled(!isActive || !store.canRejectActiveApproval)
    }
}

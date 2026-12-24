import AppKit
import Combine
import SwiftUI
import SwiftData
import WhubAgent
import WhubCore

struct AgentBookTabView: View {
    @ObservedObject var bookStore: AgentBookStore
    @ObservedObject var store: AgentStore
    @EnvironmentObject private var connections: RemoteConnectionStore
    @EnvironmentObject private var servers: RemoteServerStore
    let tab: AgentBookTabStore
    let featureActivity: RetainedPageActivity?
    let select: (AgentStore.ID) -> Void
    @Environment(\.isRetainedPageActive) private var isActive
    @Environment(\.retainedPageActivity) private var activity
    @State private var bookFocus = AgentBookFocus()
    @State private var confirmsReset = false
    @State private var spread = 0
    @State private var pageCount = 1

    var body: some View {
        VStack(spacing: 0) {
            AgentBookExchangeView(
                store: store, agentName: agentName, spread: $spread,
                pageCountChanged: { pageCount = $0 }, focus: bookFocus,
                featureActivity: featureActivity,
                questionAnswers: questionAnswersBinding(for:)
            )
            .padding(.bottom, 96)
            .overlay(alignment: .topTrailing) {
                if let error = store.errorMessage {
                    AgentBookErrorView(message: error)
                        .padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                bottomOverlay
            }
            .background(Color(nsColor: .textBackgroundColor))
            .frame(maxWidth: .infinity)
        }
        .task(id: isActive) {
            if isActive {
                bookStore.loadHosts()
                await bookStore.connect(tab.id)
            }
        }
        .onChange(of: store.id) { _, _ in confirmsReset = false }
        .alert("新しい会話を始めますか？", isPresented: $confirmsReset) {
            Button("キャンセル", role: .cancel) {}
            Button("新しい会話", action: newConversation)
        } message: {
            Text("このタブの会話をクリアします。")
        }
    }

    private var bottomOverlay: some View {
        let bubblePending = AgentBookRequestOverlayPresentation.bubbleRequest(
            active: bookStore.activePendingRequest,
            selectedTabID: bookStore.selectedTabID,
            isLatestPageVisible: spread >= max(0, pageCount - 1)
        )
        return VStack(spacing: 8) {
            if let bubblePending {
                requestBubble(for: bubblePending)
            }
            VStack(spacing: 0) {
                inputSection
                controlBar(highlightedTabID: bubblePending?.tabID)
            }
        }
    }

    private func requestBubble(for pending: AgentBookPendingRequest) -> some View {
        AgentBookRequestCardView(
            pending: pending,
            totalCount: bookStore.pendingRequests.count,
            isResponding: bookStore.isResponding(to: pending),
            answers: questionAnswersBinding(for: pending.request.id),
            showsCalloutTail: true,
            calloutTailLeadingOffset: AgentBookTabButton.calloutTailLeadingOffset(
                for: pending.tabID, in: bookStore.tabs, selectedTabID: tab.id
            ),
            onSelectTab: pending.tabID == tab.id ? nil : { select(pending.tabID) },
            onRespond: { response in
                Task { await bookStore.respond(to: pending, with: response) }
            }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private var inputSection: some View {
        AgentBookInputView(
            store: store, skillStore: tab.skillStore, historyStore: tab.historyStore,
            focus: bookFocus, agentName: agentName,
            newConversation: {
                if store.exchanges.isEmpty { newConversation() }
                else { confirmsReset = true }
            },
            resume: { await bookStore.resume($0, replacing: tab.id) },
            isResuming: bookStore.isResuming, resumeError: bookStore.resumeError
        )
    }

    private func controlBar(highlightedTabID: AgentStore.ID?) -> some View {
        HStack(spacing: 8) {
            AgentBookTabButton(
                tabs: bookStore.tabs, selection: tab.id,
                completedSessionIDs: bookStore.completedTabIDs,
                notificationDates: bookStore.notificationDates,
                highlightedTabID: highlightedTabID,
                featureActivity: featureActivity,
                select: select
            )
            .frame(minWidth: 76, idealWidth: 232, maxWidth: 232, minHeight: 36, maxHeight: 36)
            Spacer(minLength: 0)
            AgentBookNavigationView(
                spread: $spread, pageCount: pageCount, isGenerating: store.isBusy,
                focus: bookFocus, featureActivity: featureActivity
            )
            .fixedSize()
            Spacer(minLength: 0)
            let nextHost = bookStore.nextHost(in: tab.id, isConnected: isHostConnected)
            AgentBookOptionControlView(
                store: store, canChangeKind: bookStore.canChangeKind(in: tab.id),
                changeKind: { bookStore.selectNextKind(in: tab.id) },
                hostsError: bookStore.hostsError,
                canChangeHost: bookStore.canChangeHost(in: tab.id) && nextHost != nil,
                changeHost: {
                    guard let nextHost, isHostConnected(nextHost) else { return }
                    bookStore.changeHost(nextHost, in: tab.id, servers: servers)
                }
            )
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func questionAnswersBinding(for requestID: String) -> Binding<[String: String]> {
        Binding(
            get: { bookStore.questionAnswers(for: requestID) },
            set: { bookStore.setQuestionAnswers($0, for: requestID) }
        )
    }

    private var agentName: String { store.agentKind.displayName }

    private func isHostConnected(_ host: WhubCore.Host) -> Bool {
        switch host {
        case let remote as RemoteHost: connections.connection(for: remote) != nil
        case is LocalHost: true
        default: false
        }
    }

    private func newConversation() {
        bookStore.newConversation(in: tab.id)
    }

}

private struct AgentBookErrorView: View {
    let message: String

    var body: some View {
        DisclosureGroup {
            ScrollView {
                Text(message).textSelection(.enabled).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        } label: {
            Label(String(message.prefix(160)), systemImage: "exclamationmark.triangle")
                .lineLimit(2)
        }
        .foregroundStyle(.red)
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: 420)
    }
}

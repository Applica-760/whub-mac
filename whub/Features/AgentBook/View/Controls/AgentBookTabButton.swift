import Combine
import SwiftUI
import WhubAgent

struct AgentBookTabButton: View {
    static func calloutTailLeadingOffset(
        for targetTabID: AgentStore.ID,
        in tabs: [AgentBookTabStore],
        selectedTabID: AgentStore.ID
    ) -> CGFloat {
        let overflowSlotWidth: CGFloat = 22
        let tabSlotStride: CGFloat = 38
        let tabCenterOffset: CGFloat = 8
        let selectedIndex = tabs.firstIndex { $0.id == selectedTabID } ?? 0
        let visible = roundTabVisibleRange(count: tabs.count, selectedIndex: selectedIndex)
        guard let targetIndex = tabs.firstIndex(where: { $0.id == targetTabID }) else { return 24 }
        if targetIndex < visible.lowerBound { return 12 }
        if targetIndex >= visible.upperBound { return CGFloat(visible.count) * tabSlotStride + 24 }
        return overflowSlotWidth + CGFloat(targetIndex - visible.lowerBound) * tabSlotStride + tabCenterOffset
    }

    let tabs: [AgentBookTabStore]
    let selection: AgentStore.ID
    let completedSessionIDs: Set<AgentStore.ID>
    let notificationDates: [AgentStore.ID: Date]
    var highlightedTabID: AgentStore.ID? = nil
    var featureActivity: RetainedPageActivity? = nil
    let select: (AgentStore.ID) -> Void

    var body: some View {
        RoundTabButtons(tabs: tabs, selection: selection) { tab, number, isSelected in
            AgentBookRoundTab(tab: tab, number: number,
                              isSelected: isSelected,
                              isHighlighted: highlightedTabID == tab.id,
                              hasCompleted: completedSessionIDs.contains(tab.id),
                              notificationDate: notificationDates[tab.id],
                              featureActivity: featureActivity) {
                select(tab.id)
            }
        } overflow: { range in
            overflow(range)
        }
    }

    private func overflow(_ range: Range<Int>) -> some View {
        let hasCompleted = range.contains { completedSessionIDs.contains(tabs[$0].id) }
        return Menu {
            ForEach(Array(range), id: \.self) { index in
                Button { select(tabs[index].id) } label: {
                    if completedSessionIDs.contains(tabs[index].id) {
                        Label("\(tabs[index].store.agentKind.displayName) \(index + 1)・完了", systemImage: "checkmark.circle.fill")
                    } else {
                        Text("\(tabs[index].store.agentKind.displayName) \(index + 1)")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 16)
        .overlay(alignment: .bottomTrailing) {
            if hasCompleted {
                Circle().fill(.green).frame(width: 5, height: 5).allowsHitTesting(false)
            }
        }
        .opacity(range.isEmpty ? 0 : 1)
        .allowsHitTesting(!range.isEmpty)
        .accessibilityHidden(range.isEmpty)
        .accessibilityLabel("隠れた会話を選択")
        .accessibilityValue(hasCompleted ? "完了した応答があります" : "")
        .help(hasCompleted ? "完了した応答があります" : "隠れた会話を選択")
    }
}

private struct AgentBookRoundTab: View {
    @ObservedObject var tab: AgentBookTabStore
    let number: Int
    let isSelected: Bool
    let isHighlighted: Bool
    let hasCompleted: Bool
    let notificationDate: Date?
    let featureActivity: RetainedPageActivity?
    let select: () -> Void

    var body: some View {
        let purpose = tab.purpose
        Button(action: select) {
            Group {
                if let purpose {
                    Image(systemName: purpose.symbol)
                        .font(.system(size: isSelected ? 15 : 11, weight: .regular))
                } else {
                    Text("\(number)")
                        .font(.system(size: isSelected ? 18 : 10, weight: .regular).monospacedDigit())
                }
            }
                .frame(width: isSelected ? 32 : 24, height: isSelected ? 32 : 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay {
            if isHighlighted {
                Circle()
                    .stroke(Color.orange, lineWidth: 1.5)
                    .frame(width: isSelected ? 34 : 26, height: isSelected ? 34 : 26)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            ForEach(AgentBookTabPurpose.allCases.prefix(2)) { option in
                Button {
                    tab.purpose = option
                } label: {
                    Label(option.title, systemImage: option.symbol)
                        .labelStyle(.titleAndIcon)
                }
            }
            Divider()
            ForEach(AgentBookTabPurpose.allCases.dropFirst(2)) { option in
                Button {
                    tab.purpose = option
                } label: {
                    Label(option.title, systemImage: option.symbol)
                        .labelStyle(.titleAndIcon)
                }
            }
            if purpose != nil {
                Divider()
                Button {
                    tab.purpose = nil
                } label: {
                    Label("表示番号に戻す", systemImage: "number")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .modifier(AgentBookTabStatus(session: tab.store, number: number,
                                     hasCompleted: hasCompleted, notificationDate: notificationDate,
                                     featureActivity: featureActivity))
        .accessibilityLabel("\(tab.store.agentKind.displayName) \(number)・\(purpose?.title ?? "番号表示")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct AgentBookTabStatus: ViewModifier {
    @ObservedObject var session: AgentStore
    let number: Int
    let hasCompleted: Bool
    let notificationDate: Date?
    let featureActivity: RetainedPageActivity?

    func body(content: Content) -> some View {
        let waiting = session.exchanges.last(where: { $0.status == .running })?.pendingRequests.isEmpty == false
        let running = session.isBusy && !waiting
        let label = waiting ? "回答・承認待ち" : running ? "作業中" : hasCompleted ? "完了" : ""
        content
            .overlay(alignment: .bottomTrailing) {
                if waiting || running || hasCompleted {
                    AgentBookStatusBadge(color: waiting ? .orange : running ? .blue : .green,
                                         isRunning: running, notificationDate: notificationDate,
                                         featureActivity: featureActivity)
                }
            }
            .accessibilityValue(label)
            .help("\(session.agentKind.displayName) \(number)" + (label.isEmpty ? "" : "・" + label))
    }
}

private struct AgentBookStatusBadge: View {
    let color: Color
    let isRunning: Bool
    let notificationDate: Date?
    let featureActivity: RetainedPageActivity?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isRetainedPageActive) private var isActive
    @Environment(\.retainedPageActivity) private var activity
    @State private var sessionActive = true
    @State private var featureActive = true
    @State private var arrivalScale: CGFloat = 1
    @State private var ringProgress: CGFloat = 1

    private struct AnimationState: Equatable {
        let running: Bool
        let enabled: Bool
        let notificationDate: Date?
    }

    var body: some View {
        let animation = AnimationState(running: isRunning,
                                       enabled: isActive && sessionActive && featureActive && !reduceMotion,
                                       notificationDate: notificationDate)
        Circle().fill(color)
            .frame(width: 10, height: 10)
            .scaleEffect(arrivalScale)
            .overlay {
                Circle().stroke(color, lineWidth: 1.5)
                    .frame(width: 10 + 24 * ringProgress, height: 10 + 24 * ringProgress)
                    .opacity(1 - ringProgress)
            }
            .allowsHitTesting(false)
            .onReceive(activity?.isActive.eraseToAnyPublisher() ?? Just(true).eraseToAnyPublisher()) {
                sessionActive = $0
                if !$0 { resetAnimations() }
            }
            .onReceive(featureActivity?.isActive.eraseToAnyPublisher() ?? Just(true).eraseToAnyPublisher()) {
                featureActive = $0
                if !$0 { resetAnimations() }
            }
            .task(id: animation) {
                resetAnimations()
                guard animation.enabled else { return }
                await Task.yield()
                guard !Task.isCancelled, activity?.isActive.value != false,
                      featureActivity?.isActive.value != false, !animation.running else { return }
                guard let date = animation.notificationDate else { return }
                let remaining = 0.8 - Date().timeIntervalSince(date)
                guard remaining > 0 else { return }
                ringProgress = 0
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: remaining)) { ringProgress = 1 }
                withAnimation(.easeOut(duration: remaining / 2)) { arrivalScale = 2.5 }
                do { try await Task.sleep(for: .seconds(remaining / 2)) }
                catch { return }
                withAnimation(.easeIn(duration: remaining / 2)) { arrivalScale = 1 }
            }
            .onDisappear { resetAnimations() }
    }

    private func resetAnimations() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            arrivalScale = 1
            ringProgress = 1
        }
    }
}

struct AgentBookToolbar: ToolbarContent {
    @EnvironmentObject private var store: AgentBookStore
    let activate: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            AgentBookTabButton(
                tabs: store.tabs, selection: store.selectedTabID,
                completedSessionIDs: store.completedTabIDs, notificationDates: store.notificationDates
            ) { id in
                store.select(id)
                activate()
            }
            .frame(width: 232, height: 36)
            .padding(.horizontal, 6)
            .glassEffect(.regular, in: .capsule)
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarSpacer(.fixed, placement: .primaryAction)
    }
}

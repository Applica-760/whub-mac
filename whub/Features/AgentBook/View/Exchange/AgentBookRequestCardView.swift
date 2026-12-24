import SwiftUI
import WhubAgent

enum AgentBookRequestOverlayPresentation {
    struct FloatingPanel: Equatable {
        let pending: AgentBookPendingRequest
        let showsShortcutHints: Bool
    }

    static func floatingPanel(
        active: AgentBookPendingRequest?,
        isAppActive: Bool,
        isRightPaneVisible: Bool
    ) -> FloatingPanel? {
        guard let active, !isAppActive || !isRightPaneVisible else { return nil }
        return FloatingPanel(pending: active, showsShortcutHints: isAppActive)
    }

    static func bubbleRequest(
        active: AgentBookPendingRequest?,
        selectedTabID: AgentBookTabStore.ID,
        isLatestPageVisible: Bool
    ) -> AgentBookPendingRequest? {
        guard let active else { return nil }
        if active.tabID == selectedTabID && isLatestPageVisible { return nil }
        return active
    }
}

struct AgentBookRequestCardView: View {
    static func sourceTitle(for pending: AgentBookPendingRequest) -> String {
        if let purpose = pending.purpose {
            return "\(pending.agentKind.displayName) \(pending.tabIndex)（\(purpose.title)）"
        }
        return "\(pending.agentKind.displayName) \(pending.tabIndex)"
    }

    let pending: AgentBookPendingRequest
    let totalCount: Int
    var isResponding = false
    var showsShortcutHints = true
    var answers: Binding<[String: String]>? = nil
    var showsCalloutTail = false
    var calloutTailLeadingOffset: CGFloat = 28
    var onSelectTab: (() -> Void)? = nil
    let onRespond: (AgentResponse) -> Void

    @State private var detailsExpanded = false

    var body: some View {
        AgentBookResponseView(
            request: pending.request,
            detailsExpanded: detailsExpanded,
            toggleDetails: { detailsExpanded.toggle() },
            isActive: true,
            isResponding: isResponding,
            showsShortcutHints: showsShortcutHints,
            headerIcon: AnyView(sourceBadge),
            headerTrailing: totalCount > 1 ? AnyView(remainingBadge) : nil,
            externalAnswers: answers,
            respond: onRespond
        )
        .padding(14)
        .modifier(AgentBookRequestSurface())
        .background(alignment: .bottomLeading) {
            if showsCalloutTail {
                CalloutTail()
                    .fill(.regularMaterial)
                    .frame(width: 24, height: 12)
                    .overlay {
                        CalloutTail()
                            .stroke(.separator.opacity(0.6), lineWidth: 1)
                    }
                    .offset(y: 11)
                    .padding(.leading, max(16, calloutTailLeadingOffset))
            }
        }
        .padding(.bottom, showsCalloutTail ? 11 : 0)
        .frame(maxWidth: AgentBookResponseView.cardWidth, alignment: .leading)
        .onChange(of: pending.id) { _, _ in detailsExpanded = false }
    }

    private var remainingBadge: some View {
        Text("ほか\(totalCount - 1)件")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    private var sourceBadge: some View {
        let badge = ZStack {
            Circle()
                .fill(Color.orange.opacity(0.18))
                .frame(width: 22, height: 22)
            if let purpose = pending.purpose {
                Image(systemName: purpose.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
            } else {
                Text("\(pending.tabIndex)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.orange)
            }
        }
        return Group {
            if let onSelectTab {
                Button(action: onSelectTab) { badge }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.sourceTitle(for: pending))
            } else {
                badge
                    .accessibilityLabel(Self.sourceTitle(for: pending))
            }
        }
    }
}

struct AgentBookRequestSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
            }
    }
}

private struct CalloutTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

import SwiftUI

struct RoundTabButtons<Item: Identifiable, Tab: View, Overflow: View>: View {
    let tabs: [Item]
    let selection: Item.ID
    @ViewBuilder let tabContent: (Item, Int, Bool) -> Tab
    @ViewBuilder let overflow: (Range<Int>) -> Overflow
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let limit = min(5, max(1, Int((geometry.size.width - 38) / 38)))
            tabsView(limit: limit)
        }
        .frame(height: 36)
    }

    @ViewBuilder private func tabsView(limit: Int) -> some View {
        let selectedIndex = tabs.firstIndex { $0.id == selection } ?? 0
        let range = roundTabVisibleRange(count: tabs.count, selectedIndex: selectedIndex, limit: limit)
        let visible = Array(tabs.enumerated()).filter { range.contains($0.offset) }
        ZStack {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Color.clear.frame(width: 16)
                    ForEach(visible, id: \.element.id) { _, tab in
                        let selected = tab.id == selection
                        ZStack {
                            if selected {
                                Circle().fill(.clear)
                                    .frame(width: 32, height: 32)
                                    .glassEffect(.regular, in: .circle)
                                    .glassEffectID("selection", in: glassNamespace)
                                    .matchedGeometryEffect(id: "selection", in: glassNamespace)
                            } else {
                                Circle().fill(.clear)
                                    .frame(width: 24, height: 24)
                                    .glassEffect(.regular, in: .circle)
                                    .glassEffectID(tab.id, in: glassNamespace)
                            }
                        }
                        .frame(width: 32, height: 36)
                    }
                    Color.clear.frame(width: 16)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .zIndex(0)

            // Keep labels outside the glass container so the material cannot blur them.
            HStack(spacing: 6) {
                overflow(0..<range.lowerBound)
                ForEach(visible, id: \.element.id) { index, tab in
                    tabContent(tab, index + 1, tab.id == selection)
                        .frame(width: 32, height: 36)
                }
                overflow(range.upperBound..<tabs.count)
            }
            .foregroundStyle(.primary)
            .zIndex(1)
        }
        .frame(height: 36)
        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.12), value: selection)
    }
}

func roundTabVisibleRange(count: Int, selectedIndex: Int, limit: Int = 5) -> Range<Int> {
    let start = min(max(0, selectedIndex - limit / 2), max(0, count - limit))
    return start..<min(count, start + limit)
}

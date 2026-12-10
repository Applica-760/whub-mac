import AppKit
import Combine
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct AppLayoutTests {
    // LAYOUT-F-001：ウィンドウ幅が1400ptを下回ると、Inspectorを自動で折りたたみ中央ペインを200pt以上維持する
    // LAYOUT-F-002：自動折りたたみ後に狭い幅のまま手動でInspectorを開いた場合は、閉じた状態へ戻さない
    // 未検証：フルスクリーン左右分割時の実機描画と開閉アニメーション
    @Test func collapsesInspectorAndKeepsDetailVisibleWhenWideWindowShrinks() async throws {
        let wideFrame = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let window = UnconstrainedLayoutWindow(contentRect: wideFrame, styleMask: [.titled, .resizable, .fullSizeContentView],
                                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let state = LayoutTestState()
        window.contentViewController = NSHostingController(rootView: LayoutTestHost(state: state))
        window.setFrame(wideFrame, display: false)
        let content = try #require(window.contentView)

        try await waitForEditorTest {
            window.layoutIfNeeded()
            guard let sidebar = horizontalSplitHost(in: content, markerID: "sidebar"),
                  let inspector = horizontalSplitHost(in: content, markerID: "inspector"),
                  markerView(in: content, id: "detail") != nil else { return false }
            return max(sidebar.split.bounds.width, inspector.split.bounds.width) == wideFrame.width
        }

        let sidebarHost = try #require(horizontalSplitHost(in: content, markerID: "sidebar"))
        let inspectorHost = try #require(horizontalSplitHost(in: content, markerID: "inspector"))
        let detailView = try #require(markerView(in: content, id: "detail"))

        let setSidebarWidth = {
            sidebarHost.split.setPosition(640, ofDividerAt: 0)
            window.layoutIfNeeded()
        }
        let setInspectorWidth = {
            let dividerIndex = inspectorHost.split.arrangedSubviews.count - 2
            inspectorHost.split.setPosition(inspectorHost.split.bounds.width - 1200, ofDividerAt: dividerIndex)
            window.layoutIfNeeded()
        }

        if sidebarHost.split.isDescendant(of: inspectorHost.split) {
            setInspectorWidth()
            setSidebarWidth()
        } else {
            setSidebarWidth()
            setInspectorWidth()
        }

        try #require(sidebarHost.pane.frame.width == 640)
        try #require(inspectorHost.pane.frame.width == 1200)

        window.setFrame(NSRect(x: 0, y: 0, width: 1356, height: 1440), display: false)
        let collapsedAt1356 = (try? await waitForEditorTest {
            window.layoutIfNeeded()
            return !state.showsInspector && detailView.bounds.width >= 200
        }) != nil
        // LAYOUT-F-001 基準：幅1356への縮小でInspectorが自動で閉じ、中央ペインが200pt以上残る
        #expect(collapsedAt1356,
                "width=1356 showsInspector=\(state.showsInspector) detail=\(detailView.bounds.width)")

        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 1440), display: false)
        let keptAt1000 = (try? await waitForEditorTest {
            window.layoutIfNeeded()
            return !state.showsInspector
                && abs(sidebarHost.pane.frame.width + detailView.bounds.width - 1000) <= 4
                && detailView.bounds.width >= 200
        }) != nil
        // LAYOUT-F-001 基準：最小幅1000へさらに縮小してもInspectorは閉じたまま、中央ペインが200pt以上残る
        #expect(keptAt1000,
                "width=1000 showsInspector=\(state.showsInspector) sidebar=\(sidebarHost.pane.frame.width) detail=\(detailView.bounds.width)")

        state.showsInspector = true
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        // LAYOUT-F-002 基準：幅1000のまま手動でInspectorを開いても表示が維持される
        #expect(state.showsInspector)

        window.setFrame(wideFrame, display: false)
        try await waitForEditorTest {
            window.layoutIfNeeded()
            return max(sidebarHost.split.bounds.width, inspectorHost.split.bounds.width) == wideFrame.width
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 1356, height: 1440), display: false)
        let collapsedAgain = (try? await waitForEditorTest {
            window.layoutIfNeeded()
            return !state.showsInspector && detailView.bounds.width >= 200
        }) != nil
        // LAYOUT-F-001 基準：再拡大後に再度幅1356へ縮小すると、再びInspectorが自動で閉じる
        #expect(collapsedAgain,
                "second shrink showsInspector=\(state.showsInspector) detail=\(detailView.bounds.width)")
    }

    private func markerView(in root: NSView, id: String) -> NSView? {
        if root.identifier?.rawValue == id { return root }
        for child in root.subviews {
            if let found = markerView(in: child, id: id) { return found }
        }
        return nil
    }

    private func horizontalSplitHost(in root: NSView, markerID: String) -> (split: NSSplitView, pane: NSView)? {
        guard let marker = markerView(in: root, id: markerID) else { return nil }
        var current: NSView? = marker
        while let view = current, let parent = view.superview {
            if let split = parent as? NSSplitView, split.isVertical, split.arrangedSubviews.contains(view) {
                return (split, view)
            }
            current = parent
        }
        return nil
    }
}

@MainActor
private final class LayoutTestState: ObservableObject {
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    @Published var showsInspector = true
}

private struct LayoutTestHost: View {
    @ObservedObject var state: LayoutTestState

    var body: some View {
        AppLayout(columnVisibility: $state.columnVisibility, showsBottom: false, showsInspector: $state.showsInspector) {
            Color.blue.background(PaneMarker(id: "detail"))
        } sidebar: {
            Color.green.background(PaneMarker(id: "sidebar"))
        } bottom: {
            Color.yellow
        } inspector: {
            Color.red.background(PaneMarker(id: "inspector"))
        } toolbar: {
            ToolbarItem { Button("Test") {} }
        }
        .frame(minWidth: 1000, minHeight: 550)
    }
}

private struct PaneMarker: NSViewRepresentable {
    let id: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class UnconstrainedLayoutWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

import AppKit
import SwiftUI
import Testing
@testable import whub

// # ツールバーの要求仕様
//
// 元の仕様には現行のツールバーと異なる記述がある。このスイートではレイアウトを検証する。
//
// ・AgentBookのタブボタンとリンクしたUIが表示され、それぞれのボタンをクリックしたら対応するセッションの画面に移動できる
// ・Hostと接続できるボタンがあり、ホストを選択すると接続を試行する。SSH接続を確立して、他の機能もその経路を転用する
// ・Featureに移動できるボタン群がある
// ・設定ボタンから、設定画面のViewが起動する
@Suite @MainActor
struct AppLayoutTests {
    @Test func keepsDetailVisibleWhenWideColumnsShrink() async throws {
        let wideFrame = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let window = UnconstrainedLayoutWindow(contentRect: wideFrame, styleMask: [.titled, .resizable, .fullSizeContentView],
                                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = NSHostingController(rootView:
            AppLayout(columnVisibility: .constant(.all), showsBottom: false, showsInspector: .constant(true)) {
                Color.blue
            } sidebar: {
                Color.green
            } bottom: {
                Color.yellow
            } inspector: {
                Color.red
            } toolbar: {
                ToolbarItem { Button("Test") {} }
            }
            .frame(minWidth: 1000, minHeight: 550)
        )
        window.setFrame(wideFrame, display: false)
        let content = try #require(window.contentView)
        try await waitForEditorTest {
            window.layoutIfNeeded()
            let splits = tabTestViews(in: content, of: NSSplitView.self)
            return splits.count == 3 && splits[0].bounds.width == wideFrame.width && splits[1].bounds.width >= 1840
        }
        let splits = tabTestViews(in: content, of: NSSplitView.self)
        let sidebar = try #require(splits.first?.arrangedSubviews.first)
        let inspector = try #require(splits.dropFirst().first?.arrangedSubviews.last)
        let detail = try #require(splits.last)
        splits[0].setPosition(640, ofDividerAt: 0)
        window.layoutIfNeeded()
        splits[1].setPosition(splits[1].bounds.width - 1200, ofDividerAt: 0)
        window.layoutIfNeeded()
        try #require(sidebar.frame.width == 640)
        try #require(inspector.frame.width == 1200, "window=\(window.frame) splits=\(splits.map(\.frame))")

        for width in [1356, 1000, 2560] {
            window.setFrame(NSRect(x: 0, y: 0, width: width, height: 1440), display: false)
            try await waitForEditorTest {
                window.layoutIfNeeded()
                return sidebar.frame.width + detail.frame.width + inspector.frame.width == CGFloat(width)
            }
            #expect(detail.frame.width >= 200)
        }
    }
}

private final class UnconstrainedLayoutWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

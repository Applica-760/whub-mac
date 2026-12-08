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
        // Size the layout instead of the window, which the screen size of the test machine can limit.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSHostingView(rootView:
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
        content.sizingOptions = []
        window.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        try await waitForEditorTest {
            content.layoutSubtreeIfNeeded()
            return tabTestViews(in: content, of: NSSplitView.self).count == 3
        }
        let splits = tabTestViews(in: content, of: NSSplitView.self)
        let sidebar = try #require(splits.first?.arrangedSubviews.first)
        let inspector = try #require(splits.dropFirst().first?.arrangedSubviews.last)
        let detail = try #require(splits.last)
        splits[1].setPosition(600, ofDividerAt: 0)
        splits[0].setPosition(640, ofDividerAt: 0)
        content.layoutSubtreeIfNeeded()
        try #require(sidebar.frame.width == 640)
        try #require(inspector.frame.width == 1200)

        for width in [1356, 1000, 2560] {
            content.setFrameSize(NSSize(width: width, height: 1440))
            try await waitForEditorTest {
                content.layoutSubtreeIfNeeded()
                return sidebar.frame.width + detail.frame.width + inspector.frame.width == CGFloat(width)
            }
            #expect(detail.frame.width >= 200)
        }
    }
}

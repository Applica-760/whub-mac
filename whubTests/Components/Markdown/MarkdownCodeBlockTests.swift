import AppKit
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct MarkdownCodeBlockTests {
    // MD-F-009：コードブロックの長い行は折り返さず、横スクロールで表示する
    @Test func longCodeLineScrollsHorizontallyWithoutWrapping() async throws {
        let code = String(repeating: "word ", count: 40) + "END\n"
        let host = NSHostingView(rootView: MarkdownCodeBlock(code: code))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 160)

        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return findViews(in: host, of: NSTextView.self).contains { $0.string == code }
        }

        let text = try #require(findViews(in: host, of: NSTextView.self).first { $0.string == code })
        let scroll = try #require(text.enclosingScrollView)
        let manager = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        let end = (code as NSString).range(of: "END")
        let endGlyphs = manager.glyphRange(forCharacterRange: end, actualCharacterRange: nil)
        var firstLine = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
        // MD-F-009 基準：行末は最初の表示行にある
        #expect(NSMaxRange(endGlyphs) <= NSMaxRange(firstLine))

        let endBounds = manager.boundingRect(forGlyphRange: endGlyphs, in: container)
            .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        // MD-F-009 基準：最初は表示範囲外にある行末が、横スクロールで見える
        #expect(scroll.hasHorizontalScroller)
        #expect(endBounds.minX >= scroll.documentVisibleRect.maxX)
        text.scrollRangeToVisible(end)
        #expect(scroll.documentVisibleRect.contains(endBounds))
        withExtendedLifetime(host) {}
    }
}

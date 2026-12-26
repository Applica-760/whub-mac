import AppKit
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct MarkdownQuoteViewTests {
    // MD-F-010 基準：複数段落の引用全体の左側に縦線が表示される
    @Test(arguments: [ColorScheme.light, .dark])
    func ruleSpansAllQuotedParagraphs(colorScheme: ColorScheme) async throws {
        let firstParagraph = "First quoted paragraph"
        let lastParagraph = "Second quoted paragraph"
        let source = "Before quote\n\n> \(firstParagraph)\n>\n> \(lastParagraph)\n\nAfter quote"
        let host = NSHostingView(rootView: MarkdownView(source: source).environment(\.colorScheme, colorScheme))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return findViews(in: host, of: NSTextView.self).first?.string.contains("After quote") == true
        }

        let text = try #require(findViews(in: host, of: NSTextView.self).first)
        let rendered = text.string as NSString
        let first = rendered.range(of: firstParagraph)
        let last = rendered.range(of: lastParagraph)
        try #require(first.location != NSNotFound && last.location != NSNotFound)
        let manager = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        let glyphs = manager.glyphRange(forCharacterRange: NSUnionRange(first, last), actualCharacterRange: nil)
        let quoteBounds = manager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)

        let rule = try #require(text.subviews.compactMap { $0 as? MarkdownQuoteView }.first)
        #expect(rule.frame.width > 0 && rule.frame.maxX < quoteBounds.minX)
        #expect(rule.frame.minY <= quoteBounds.minY && rule.frame.maxY >= quoteBounds.maxY)

        let scroll = try #require(text.enclosingScrollView)
        scroll.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        let ruleBounds = rule.convert(rule.bounds, to: scroll)
        let sample = NSRect(x: ruleBounds.minX, y: floor(ruleBounds.midY), width: ruleBounds.width + 5, height: 2)
        let bitmap = try #require(scroll.bitmapImageRepForCachingDisplay(in: sample))
        scroll.cacheDisplay(in: sample, to: bitmap)
        let ruleColor = try #require(bitmap.colorAt(x: 1, y: 1))
        let backgroundColor = try #require(bitmap.colorAt(x: bitmap.pixelsWide - 1, y: 1))
        // MD-F-010 基準：画面に描いた引用線は隣の背景と色が異なる
        #expect(ruleColor != backgroundColor)
        withExtendedLifetime(host) {}
    }
}

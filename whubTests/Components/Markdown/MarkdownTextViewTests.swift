import AppKit
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct MarkdownTextViewTests {
    // MD-F-008：本文を範囲選択してコピーすると、数式は元のMarkdown記法でコピーされる
    @Test func selectionCopiesFormulaSource() async throws {
        let formulaParagraph = "Inline $x^2$"
        let outsideSelection = "Outside selection"
        let source = "\(formulaParagraph)\n\n\(outsideSelection)"
        let host = NSHostingView(rootView: MarkdownView(source: source))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 200)

        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return findViews(in: host, of: NSTextView.self).contains { $0.string.contains(outsideSelection) }
        }

        let text = try #require(findViews(in: host, of: NSTextView.self).first { $0.string.contains(outsideSelection) })
        let end = (text.string as NSString).range(of: outsideSelection).location
        try #require(end != NSNotFound)
        text.setSelectedRange(NSRange(location: 0, length: end))
        let pasteboard = NSPasteboard.withUniqueName()
        try #require(text.writeSelection(to: pasteboard, type: .string))
        let copied = try #require(pasteboard.string(forType: .string))

        // MD-F-008 基準：数式を区切り記号ごと復元する
        #expect(copied.contains(formulaParagraph))
        // MD-F-008 基準：選択範囲の外の文は入らない
        #expect(!copied.contains(outsideSelection))
        withExtendedLifetime(host) {}
    }
}

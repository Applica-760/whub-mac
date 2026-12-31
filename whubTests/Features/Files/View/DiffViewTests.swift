import AppKit
import SwiftUI
import Testing
import WhubGit
@testable import whub

@Suite @MainActor
struct DiffViewTests {
    @Test(arguments: [
        ("", ""),
        ("", "added\n"),
        ("deleted\n", ""),
        ("top\nold\nbottom\n", "top\nnew\nextra\nbottom\n"),
        ("\u{FEFF}日本語😀\r\nlast", "\u{FEFF}日本語😀\r\nlast\r\n"),
    ])
    func alignedDiffPreservesWholeFilesAndOriginalCopyText(before: String, after: String) {
        let layout = DiffLayout(before: before, after: after)
        #expect(layout.before.count == layout.after.count)
        #expect(layout.before.map(\.source).joined() == before)
        #expect(layout.after.map(\.source).joined() == after)
        for (lines, original) in [(layout.before, before), (layout.after, after)] {
            let range = NSRange(location: 0, length: lines.map(\.displayText).joined().utf16.count)
            #expect(DiffLayout.copiedText(lines: lines, range: range) == original)
        }
    }

    @Test func alignedDiffPreservesLineNumbersChangesAndPartialCopy() {
        let deleted = DiffLayout(before: "top\nremoved\nbottom\n", after: "top\nbottom\n")
        #expect(deleted.before.map(\.number) == [1, 2, 3])
        #expect(deleted.after.map(\.number) == [1, nil, 2])
        #expect(deleted.before[1].change == .deleted)
        #expect(deleted.after[1].change == nil)
        #expect(DiffLayout.copiedText(lines: deleted.after, range: NSRange(location: 4, length: 8)) == "bottom\n")
        let added = DiffLayout(before: "top\nbottom", after: "top\nadded\nbottom")
        #expect(added.before.map(\.number) == [1, nil, 2])
        #expect(added.after[1].change == .added)
        let changed = DiffLayout(before: "old\n", after: "new\n")
        #expect(changed.before[0].change == .modified)
        #expect(changed.after[0].change == .modified)
    }

    @Test func diffFoldsUnchangedLinesAndExpandsThem() throws {
        let lines = (1...30).map { "line\($0)\n" }
        var changed = lines
        changed[9] = "changed10\n"
        changed[24] = "changed25\n"
        let original = DiffLayout(before: lines.joined(), after: changed.joined())
        let folded = original.folded(expanded: [])
        #expect(folded.before.count == folded.after.count)
        #expect(folded.before.compactMap(\.number) == [7, 8, 9, 10, 11, 12, 13, 22, 23, 24, 25, 26, 27, 28])
        let markers = folded.before.compactMap(\.foldedRange)
        #expect(markers == [0..<6, 13..<21, 28..<30])
        #expect(folded.after.compactMap(\.foldedRange) == markers)
        let expanded = original.folded(expanded: [13])
        #expect(expanded.before.compactMap(\.foldedRange) == [0..<6, 28..<30])
        #expect(expanded.before.count == expanded.after.count)
        let text = folded.before.map(\.displayText).joined()
        let copied = DiffLayout.copiedText(lines: folded.before, range: NSRange(location: 0, length: text.utf16.count))
        #expect(!copied.contains("行を表示"))
        #expect(copied == folded.before.filter { $0.number != nil }.map(\.source).joined())
        let unchanged = DiffLayout(before: lines.joined(), after: lines.joined()).folded(expanded: [])
        #expect(unchanged.before.compactMap(\.foldedRange) == [0..<30])
        #expect(DiffLayout(before: lines.joined(), after: lines.joined()).folded(expanded: [0]).before.map(\.source).joined() == lines.joined())
    }

    @Test func diffRendererIsReadOnlyAlignedAndScrollsTogether() async throws {
        let before = (0..<100).map { "line\($0) " + String(repeating: "content ", count: 30) + "\n" }.joined()
        let after = (0..<30).map { "inserted\($0)\n" }.joined() + before
        let frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: DiffView(before: before, after: after,
                                                  fileURL: URL(fileURLWithPath: "/file.swift")))
        host.frame = frame
        window.contentView = host
        func editors(in view: NSView) -> [CodeTextView] {
            if let editor = view as? CodeTextView { return [editor] }
            return view.subviews.flatMap { editors(in: $0) }
        }
        try await waitUntil {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            return editors(in: host).count == 2
        }
        let panes = editors(in: host)
        #expect(panes.allSatisfy { !$0.isEditable && $0.isSelectable })
        #expect(panes.allSatisfy { !$0.validateMenuItem(NSMenuItem(title: "Save", action: #selector(CodeTextView.saveDocument(_:)), keyEquivalent: "s")) })
        let left = try #require(panes.first { $0.diffLines?.first?.number == nil })
        let right = try #require(panes.first { $0.diffLines?.first?.change == .added })
        func y(of text: CodeTextView) throws -> CGFloat {
            let manager = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            manager.ensureLayout(for: container)
            let index = (text.string as NSString).range(of: "line2 ").location
            let glyph = manager.glyphIndexForCharacter(at: index)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }
        #expect(try y(of: left) == y(of: right))
        let leftScroll = try #require(left.enclosingScrollView)
        let rightScroll = try #require(right.enclosingScrollView)
        for scroll in [leftScroll, rightScroll] {
            let ruler = try #require(scroll.verticalRulerView)
            #expect(scroll.contentView.frame.minX >= scroll.convert(ruler.bounds, from: ruler).maxX)
        }
        leftScroll.contentView.scroll(to: NSPoint(x: 100, y: 100))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: leftScroll.contentView)
        #expect(leftScroll.contentView.bounds.minX > 0)
        #expect(rightScroll.contentView.bounds.origin == leftScroll.contentView.bounds.origin)
        rightScroll.contentView.scroll(to: NSPoint(x: 200, y: 200))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: rightScroll.contentView)
        #expect(rightScroll.contentView.bounds.origin == leftScroll.contentView.bounds.origin)
        let markerOffset = (left.string as NSString).range(of: "⋯").location
        #expect(markerOffset != NSNotFound)
        let manager = try #require(left.layoutManager)
        let container = try #require(left.textContainer)
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndexForCharacter(at: markerOffset)
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let point = left.convert(NSPoint(x: rect.midX + left.textContainerOrigin.x,
                                         y: rect.midY + left.textContainerOrigin.y), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        left.mouseDown(with: click)
        try await waitUntil {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            return left.diffLines?.contains(where: { $0.foldedRange != nil }) == false
        }
        #expect(right.diffLines?.contains(where: { $0.foldedRange != nil }) == false)
        withExtendedLifetime(host) {}
    }

    @Test func diffScrollSyncClampsToEachDocumentWithoutMovingSource() {
        let left = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        let right = NSScrollView(frame: left.frame)
        left.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 1000))
        right.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 1000))
        let sync = DiffScrollSync()
        sync.attach(left, before: true)
        sync.attach(right, before: false)
        left.contentView.scroll(to: NSPoint(x: 900, y: 100))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: left.contentView)
        #expect(left.contentView.bounds.minX == 900)
        #expect(right.contentView.bounds.maxX == 500)
        #expect(right.contentView.bounds.minY == 100)
        right.contentView.scroll(to: NSPoint(x: 40, y: 200))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: right.contentView)
        #expect(left.contentView.bounds.origin == NSPoint(x: 40, y: 200))
        sync.disconnect()
        left.contentView.scroll(to: NSPoint(x: 200, y: 300))
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: left.contentView)
        #expect(right.contentView.bounds.origin == NSPoint(x: 40, y: 200))
    }
}

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import whub

@Suite @MainActor
struct MarkdownViewTests {
    // MD-F-016：Markdownリンクをラベルとリンク先を保って表示する
    @Test func rendersLinkLabelAndDestination() async throws {
        let label = "Guide"
        let destination = try #require(URL(string: "https://example.com/guide"))
        let source = "See [\(label)](\(destination.absoluteString)) for details."
        let host = NSHostingView(rootView: MarkdownView(source: source))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 160)

        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textView(in: host)?.string.isEmpty == false
        }

        let storage = try #require(textView(in: host)?.textStorage)
        // MD-F-016 基準：前後の本文とリンクのラベルが一続きで表示される
        #expect(storage.string == "See Guide for details.\n")
        let labelRange = (storage.string as NSString).range(of: label)
        try #require(labelRange.location != NSNotFound)
        var linkedRange = NSRange()
        let link = storage.attribute(.link, at: labelRange.location, effectiveRange: &linkedRange) as? URL
        // MD-F-016 基準：ラベルの範囲だけに元のURLが付く
        #expect(link == destination)
        #expect(linkedRange == labelRange)
        withExtendedLifetime(host) {}
    }

    // MD-F-003：インラインコードを、SF Monoのフォントファミリーと、secondaryLabelColorの不透明度16%の背景色で描画する
    // MD-F-004：インライン数式を本文と同じ行に描画する
    // 未検証：数式の画像の中身、数式の大きさと縦位置
    @Test(arguments: [ColorScheme.light, .dark])
    func inlineCodeAndFormulaRenderWithinParagraph(colorScheme: ColorScheme) async throws {
        let source = "Before `let value = 1` and $x^2$ after"
        let formulas = MarkdownDocument(source: source).blocks.flatMap { $0.text.runs.compactMap { $0[MarkdownFormulaAttribute.self] } }
        #expect(formulas == [MarkdownFormula(source: "$x^2$", latex: "x^2", display: false)])
        let host = NSHostingView(rootView: MarkdownView(source: source)
            .environment(\.colorScheme, colorScheme))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 200)

        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textView(in: host)?.string == "Before let value = 1 and \u{FFFC} after\n"
        }

        let text = try #require(textView(in: host))
        let storage = try #require(text.textStorage)
        let codeRange = (storage.string as NSString).range(of: "let value = 1")
        let afterIndex = NSMaxRange(codeRange)
        // MD-F-003 基準：コードの前後の本文には背景色を付けない
        #expect(storage.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(storage.attribute(.backgroundColor, at: afterIndex, effectiveRange: nil) == nil)
        let codeFamily = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular).familyName
        var codeBackground: NSColor?
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            codeBackground = NSColor.secondaryLabelColor.withAlphaComponent(0.16).usingColorSpace(.sRGB)
        }
        try #require(codeBackground != nil)
        storage.enumerateAttributes(in: codeRange) { attributes, _, _ in
            // MD-F-003 基準：コード全体の書体はSF Mono
            #expect((attributes[.font] as? NSFont)?.familyName == codeFamily)
            // MD-F-003 基準：コード全体の背景色は、ライト／ダークそれぞれのsecondaryLabelColorの不透明度16%
            #expect((attributes[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB) == codeBackground)
        }
        let manager = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: codeRange, actualCharacterRange: nil)
        let bounds = manager.boundingRect(forGlyphRange: glyphs, in: container)
        #expect(bounds.width > 0 && bounds.height > 0)
        let formulaRange = (storage.string as NSString).range(of: "\u{FFFC}")
        try #require(formulaRange.location != NSNotFound)
        #expect(storage.attribute(.markdownFormulaSource, at: formulaRange.location, effectiveRange: nil) as? String == "$x^2$")
        let attachment = try #require(storage.attribute(.attachment, at: formulaRange.location, effectiveRange: nil) as? NSTextAttachment)
        let image = try #require(attachment.image)
        #expect(image.size.width > 0 && image.size.height > 0)
        let formulaGlyphs = manager.glyphRange(forCharacterRange: formulaRange, actualCharacterRange: nil)
        let formulaBounds = manager.boundingRect(forGlyphRange: formulaGlyphs, in: container)
        #expect(formulaBounds.width > 0 && formulaBounds.height > 0)
        // MD-F-004 基準：数式は前の文字に続けて、本文と同じ行に並ぶ
        #expect(formulaBounds.minX > bounds.maxX)
        #expect(formulaBounds.intersects(NSRect(x: formulaBounds.minX, y: bounds.minY, width: formulaBounds.width, height: bounds.height)))
        withExtendedLifetime(host) {}
    }

    // MD-F-001：Markdownの表を行と列のある表として描画する
    // MD-F-002：コードを本文から独立したブロックとして描画する
    // 未検証：表の罫線と見出し行の背景、列の中央揃えと右揃え
    // 未検証：コードの書体とブロックの背景、本文内で確保した領域とコードの表示位置の一致
    @Test(arguments: [ColorScheme.light, .dark])
    func markdownRendersTableAndCodeBlock(colorScheme: ColorScheme) async throws {
        let source = """
        # Heading

        | Fruit | Color |
        | --- | --- |
        | Apple | Red |
        | Banana | Yellow |

        ```swift
        let x = 1
        ```
        """
        let blocks = MarkdownDocument(source: source).blocks
        try #require(blocks.count == 3)
        #expect(blocks.first?.kind == .header(level: 1))
        if case .table(let columns) = blocks[1].kind {
            #expect(columns.count == 2)
            #expect(blocks[1].children.count == 3)
        } else {
            Issue.record("Markdown table was not preserved")
        }
        #expect(blocks.last?.kind == .codeBlock(languageHint: "swift"))
        let cells = [["Fruit", "Color"], ["Apple", "Red"], ["Banana", "Yellow"]]
        let host = NSHostingView(rootView: MarkdownView(source: source)
            .environment(\.colorScheme, colorScheme))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        let expectedText = "Heading\n" + cells.flatMap { $0 }.joined(separator: "\n") + "\n\u{FFFC}\n"

        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textViews(in: host).count == 2
        }

        let text = try #require(textView(in: host))
        let manager = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        manager.ensureLayout(for: container)
        // MD-F-001 基準：見出し行を含め、すべてのセルの文字に描画領域がある
        let rows = try cells.map { row in
            try row.map { cell in
                let range = (text.string as NSString).range(of: cell)
                try #require(range.location != NSNotFound)
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let bounds = manager.boundingRect(forGlyphRange: glyphs, in: container)
                #expect(bounds.width > 0 && bounds.height > 0)
                return bounds
            }
        }
        // MD-F-001 基準：同じ行のセルは上端が揃い、重ならずに左から右に並ぶ
        for row in rows {
            #expect(abs(row[0].minY - row[1].minY) < 1)
            #expect(row[0].maxX < row[1].minX)
        }
        // MD-F-001 基準：同じ列のセルは左端が揃い、各行は重ならずに上から下へ並ぶ
        for index in 1..<rows.count {
            for column in 0..<2 {
                #expect(abs(rows[index][column].minX - rows[0][column].minX) < 1)
                #expect(rows[index - 1][column].maxY < rows[index][column].minY)
            }
        }
        #expect(text.string == expectedText)
        // MD-F-002 基準：コードは本文と別の表示領域に、末尾の改行まで保持して表示される
        let code = try #require(textViews(in: host).first { $0 !== text })
        #expect(code.string == "let x = 1\n")
        #expect(!code.isHiddenOrHasHiddenAncestor)
        let codeBounds = code.convert(code.bounds, to: text)
        #expect(codeBounds.width > 0 && codeBounds.height > 0)
        let lastRowBottom = try #require(rows.last?.map(\.maxY).max()) + text.textContainerOrigin.y
        // MD-F-002 基準：表の後に書いたコードブロックは表の下に表示される
        #expect(codeBounds.minY > lastRowBottom)
        withExtendedLifetime(host) {}
    }

    // MD-F-007：内容や表示幅が変わって再描画しても、選択範囲とスクロール位置を保つ
    // MD-F-011：内容と表示幅の変更を表示に反映する
    @Test func contentAndWidthUpdatesPreserveSelectionAndScrollPosition() async throws {
        let source = (1...32).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let host = NSHostingView(rootView: MarkdownView(source: source))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 180)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textView(in: host)?.string.contains("Paragraph 32") == true
        }

        let text = try #require(textView(in: host))
        let scroll = try #require(text.enclosingScrollView)
        let selection = (text.string as NSString).range(of: "Paragraph 20")
        try #require(selection.location != NSNotFound)
        text.setSelectedRange(selection)
        text.scrollRangeToVisible(selection)
        let visible = scroll.documentVisibleRect
        try #require(visible.minY > 1)

        let originalText = text.string
        let appended = String(repeating: "More text ", count: 40) + "in the final paragraph."
        func appendedLineCount(in text: NSTextView) throws -> Int {
            let range = (text.string as NSString).range(of: appended)
            try #require(range.location != NSNotFound)
            let manager = try #require(text.layoutManager)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var count = 0
            manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
            try #require(count > 0)
            return count
        }

        host.rootView = MarkdownView(source: source + "\n\n" + appended)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            guard let currentText = textView(in: host)?.string else { return false }
            return !currentText.isEmpty && currentText != originalText
        }
        let afterContent = try #require(textView(in: host))
        let contentScroll = try #require(afterContent.enclosingScrollView)
        // MD-F-011 基準：追記した段落が本文末尾に表示される
        #expect(afterContent.string.trimmingCharacters(in: .newlines).hasSuffix(appended))
        // MD-F-007 基準：末尾に本文が追加されても、選択範囲と縦スクロール位置を保つ
        #expect(afterContent.selectedRange() == selection)
        #expect(abs(contentScroll.documentVisibleRect.minY - visible.minY) < 1)

        let initialLineCount = try appendedLineCount(in: afterContent)
        host.frame.size.width = 420
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            guard let width = textView(in: host)?.enclosingScrollView?.documentVisibleRect.width else { return false }
            return width < visible.width
        }
        let afterResize = try #require(textView(in: host))
        let resizedScroll = try #require(afterResize.enclosingScrollView)
        let resizedLineCount = try appendedLineCount(in: afterResize)
        // MD-F-011 基準：幅を狭めると、長い段落がより多くの行に折り返される
        #expect(resizedLineCount > initialLineCount)
        // MD-F-007 基準：表示幅を狭めても、選択範囲と縦スクロール位置を保つ
        #expect(afterResize.selectedRange() == selection)
        #expect(abs(resizedScroll.documentVisibleRect.minY - visible.minY) < 1)
        withExtendedLifetime(host) {}
    }

    // MD-F-015：ライト／ダークの切り替えを引用線の色に反映する
    @Test func appearanceChangeUpdatesQuoteRuleColor() async throws {
        let source = "> Quoted text"
        let host = NSHostingView(rootView: MarkdownView(source: source).environment(\.colorScheme, .light))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 160)

        func renderedQuoteColors() -> (rule: NSColor, background: NSColor)? {
            guard let text = textView(in: host), let scroll = text.enclosingScrollView,
                  let rule = text.subviews.first(where: { $0 is MarkdownQuoteView }) else { return nil }
            scroll.drawsBackground = true
            scroll.backgroundColor = .gray
            let bounds = rule.convert(rule.bounds, to: scroll)
            let sample = NSRect(x: bounds.minX, y: floor(bounds.midY), width: bounds.width + 5, height: 2)
            guard let bitmap = scroll.bitmapImageRepForCachingDisplay(in: sample) else { return nil }
            scroll.cacheDisplay(in: sample, to: bitmap)
            guard let ruleColor = bitmap.colorAt(x: 1, y: 1),
                  let background = bitmap.colorAt(x: bitmap.pixelsWide - 1, y: 1) else { return nil }
            return (ruleColor, background)
        }

        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textView(in: host)?.string.contains("Quoted text") == true
        }
        let light = try #require(renderedQuoteColors())

        host.rootView = MarkdownView(source: source).environment(\.colorScheme, .dark)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            guard let current = renderedQuoteColors() else { return false }
            return current.rule != light.rule
        }
        let dark = try #require(renderedQuoteColors())
        // MD-F-015 基準：背景色を固定しても、外観の切り替え後に引用線の描画色が変わる
        #expect(light.background == dark.background)
        #expect(light.rule != dark.rule)
        #expect(light.rule != light.background && dark.rule != dark.background)
        withExtendedLifetime(host) {}
    }

    // MD-F-010：見出し・リスト・引用・区切り線を描画する
    // MD-F-017：入れ子リストでも親項目の番号・順序と子項目の字下げを保つ
    @Test(arguments: [ColorScheme.light, .dark])
    func rendersHeadingsListsQuotesAndRules(colorScheme: ColorScheme) async throws {
        let source = """
        # Heading

        Body text

        - Bullet item

        3. First step
           - Nested item
        4. Second step

        > Quoted text

        ---

        After rule
        """
        let host = NSHostingView(rootView: MarkdownView(source: source).environment(\.colorScheme, colorScheme))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 360)
        try await waitForEditorTest {
            host.layoutSubtreeIfNeeded()
            return textView(in: host)?.string.contains("After rule") == true
        }

        let storage = try #require(textView(in: host)?.textStorage)
        let rendered = storage.string as NSString
        func location(of label: String) throws -> Int {
            let index = rendered.range(of: label).location
            try #require(index != NSNotFound, "Missing rendered text: \(label)")
            return index
        }

        let heading = try location(of: "Heading")
        let body = try location(of: "Body text")
        let headingFont = try #require(storage.attribute(.font, at: heading, effectiveRange: nil) as? NSFont)
        let bodyFont = try #require(storage.attribute(.font, at: body, effectiveRange: nil) as? NSFont)
        // MD-F-010 基準：見出しは本文より大きい書体で描画される
        #expect(headingFont.pointSize > bodyFont.pointSize)

        let lines = storage.string.split(separator: "\n")
        // MD-F-010 基準：箇条書きには印が付く
        #expect(lines.contains { $0.hasPrefix("•") && $0.hasSuffix("Bullet item") })
        // MD-F-017 基準：親の番号は3から始まり、子項目を挟んで4に続く
        #expect(lines.contains { $0.hasPrefix("3.") && $0.hasSuffix("First step") })
        #expect(lines.contains { $0.hasPrefix("•") && $0.hasSuffix("Nested item") })
        #expect(lines.contains { $0.hasPrefix("4.") && $0.hasSuffix("Second step") })
        let firstStep = try location(of: "First step")
        let nestedItem = try location(of: "Nested item")
        let secondStep = try location(of: "Second step")
        #expect(firstStep < nestedItem && nestedItem < secondStep)

        func indent(at index: Int) throws -> CGFloat {
            let style = try #require(storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
            return style.firstLineHeadIndent
        }
        let parentIndent = try indent(at: firstStep)
        // MD-F-017 基準：子項目だけが親より深く字下げされる
        let childIndent = try indent(at: nestedItem)
        let nextParentIndent = try indent(at: secondStep)
        #expect(childIndent > parentIndent)
        #expect(nextParentIndent == parentIndent)

        let quote = try location(of: "Quoted text")
        let quoteStyle = try #require(storage.attribute(.paragraphStyle, at: quote, effectiveRange: nil) as? NSParagraphStyle)
        // MD-F-010 基準：引用の左側に線がある
        #expect(quoteStyle.textBlocks.contains { $0.width(for: .border, rectEdge: .minXEdge) > 0 })

        let afterRule = try location(of: "After rule")
        let quoteEnd = NSMaxRange(rendered.paragraphRange(for: NSRange(location: quote, length: 0)))
        try #require(afterRule > quoteEnd)
        let ruleStyle = try #require(storage.attribute(.paragraphStyle, at: quoteEnd, effectiveRange: nil) as? NSParagraphStyle)
        // MD-F-010 基準：引用と次の本文の間に横線がある
        #expect(ruleStyle.textBlocks.contains { $0.width(for: .border, rectEdge: .maxYEdge) > 0 })
        withExtendedLifetime(host) {}
    }

    private func textView(in view: NSView) -> NSTextView? {
        textViews(in: view).first
    }
}

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import whub

// MD-F-007：内容・表示幅・ライト／ダークが変わって再描画しても、選択範囲とスクロール位置を保つ
// 未作成：要求の文言は未合意
// MD-F-008：本文を範囲選択してコピーすると、コードと数式は元のMarkdown記法でコピーされる
// 未作成：要求の文言は未合意。利用側の AgentBookViewTests.copyingSelectionRestoresCodeAndFormulaSources() だけが確認している
// MD-F-009：コードブロックの長い行は折り返さず、横スクロールで表示する
// 未作成：要求の文言は未合意
// MD-F-010：見出し・リスト・引用・区切り線を描画する
// 未作成：要求の文言は未合意
// MD-F-011：内容・表示幅・ライト／ダークが変わると、表示がそれに追従する
// 未作成：要求の文言は未合意
@Suite @MainActor
struct MarkdownDocumentTests {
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

    private func textView(in view: NSView) -> NSTextView? {
        textViews(in: view).first
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        let current = (view as? NSTextView).map { [$0] } ?? []
        return current + view.subviews.flatMap { textViews(in: $0) }
    }
}

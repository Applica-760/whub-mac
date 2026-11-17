import AppKit
import CoreFoundation
import Highlighter
import WhubGit

actor CodeHighlighter {
    static let shared = CodeHighlighter()
    private lazy var highlighter = Highlighter()

    nonisolated struct Request: Equatable, Sendable {
        let source: String
        let language: String?
        let dark: Bool
        let diffLines: [DiffLine]?
    }

    // Only immutable snapshots leave the actor; its parser and mutable buffers stay isolated.
    nonisolated struct Result: @unchecked Sendable {
        let text: NSAttributedString
    }

    @MainActor
    static func apply(_ result: Result, to storage: NSTextStorage) {
        // Compare without bridging every attribute dictionary into Swift.
        let target = result.text as CFAttributedString
        let current = storage as CFAttributedString
        var changes: [NSRange] = []
        var index = 0
        while index < result.text.length {
            var targetRange = CFRange(), currentRange = CFRange()
            let targetAttributes = CFAttributedStringGetAttributes(target, index, &targetRange)!
            let currentAttributes = CFAttributedStringGetAttributes(current, index, &currentRange)!
            let end = min(targetRange.location + targetRange.length, currentRange.location + currentRange.length)
            if !CFEqual(targetAttributes, currentAttributes) {
                changes.append(NSRange(location: index, length: end - index))
            }
            index = end
        }
        guard !changes.isEmpty else { return }
        storage.beginEditing()
        for range in changes {
            storage.setAttributes(result.text.attributes(at: range.location, effectiveRange: nil), range: range)
        }
        storage.endEditing()
    }

    func highlight(_ request: Request) -> Result? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            let themeName = request.dark ? "night-owl" : "xcode"
            if highlighter?.theme.name != themeName {
                highlighter?.setTheme(themeName, withFont: font.fontName, ofSize: 13)
            }
            let highlighted = request.language.flatMap { highlighter?.highlight(request.source, as: $0) }
            guard !Task.isCancelled else { return nil }
            let text = NSMutableAttributedString(string: request.source, attributes: [
                .font: font, .foregroundColor: NSColor.labelColor,
            ])
            if let highlighted, highlighted.string == request.source {
                highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { attributes, range, _ in
                    var attributes = attributes
                    attributes.removeValue(forKey: .paragraphStyle)
                    text.addAttributes(attributes, range: range)
                }
            }
            if request.language == "markdown" {
                text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
                applyMarkdownHighlight(to: text, source: request.source)
            }
            guard !Task.isCancelled else { return nil }
            if let diffLines = request.diffLines {
                var offset = 0
                for line in diffLines {
                    let length = line.displayText.utf16.count
                    let color: NSColor? = switch line.change {
                    case .added: .systemGreen
                    case .deleted: .systemRed
                    case .modified: .systemOrange
                    case nil: nil
                    }
                    if let color {
                        text.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.18),
                                          range: NSRange(location: offset, length: length))
                    }
                    if line.foldedRange != nil {
                        text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                          range: NSRange(location: offset, length: length))
                    }
                    offset += length
                }
            }
            // Match TextKit's fallback fonts before comparing attributes on the UI thread.
            text.fixAttributes(in: NSRange(location: 0, length: text.length))
            guard !Task.isCancelled else { return nil }
            return Result(text: NSAttributedString(attributedString: text))
        }
    }

    private func applyMarkdownHighlight(to storage: NSMutableAttributedString, source: String) {
        guard let markdown = try? AttributedString(markdown: source, options: .init(
            interpretedSyntax: .full, appliesSourcePositionAttributes: true
        )) else { return }
        // Markdown positions use UTF-8 columns; NSTextStorage ranges use UTF-16.
        var utf16Offsets = [Int](repeating: -1, count: source.utf8.count + 1)
        var byteOffset = 0
        var utf16Offset = 0
        var lineStarts = [0]
        utf16Offsets[0] = 0
        for scalar in source.unicodeScalars {
            byteOffset += scalar.utf8.count
            utf16Offset += scalar.value > 0xFFFF ? 2 : 1
            utf16Offsets[byteOffset] = utf16Offset
            if scalar.value == 10 { lineStarts.append(byteOffset) }
        }
        let text = source as NSString
        for run in markdown.runs {
            guard let intent = run.inlinePresentationIntent, !intent.contains(.code),
                  let position = run.markdownSourcePosition,
                  position.startLine > 0, position.startLine <= lineStarts.count,
                  position.endLine > 0, position.endLine <= lineStarts.count else { continue }
            let bold = intent.contains(.stronglyEmphasized)
            let italic = intent.contains(.emphasized)
            let strike = intent.contains(.strikethrough)
            guard bold || italic || strike else { continue }
            let start = lineStarts[position.startLine - 1] + position.startColumn - 1
            let end = lineStarts[position.endLine - 1] + position.endColumn
            guard start >= 0, end >= start, end < utf16Offsets.count,
                  utf16Offsets[start] >= 0, utf16Offsets[end] >= 0 else { continue }
            let range = NSRange(location: utf16Offsets[start], length: utf16Offsets[end] - utf16Offsets[start])
            let color: NSColor = strike ? .secondaryLabelColor : bold ? .systemOrange : .systemPurple
            storage.addAttribute(.foregroundColor, value: color, range: range)
            for direction in [-1, 1] {
                var edge = direction < 0 ? range.location : NSMaxRange(range)
                var remaining = (bold: bold, italic: italic, strike: strike)
                while true {
                    let markers: [(String, Bool)] = [
                        ("~~", remaining.strike), ("~", remaining.strike),
                        ("*", remaining.italic), ("_", remaining.italic),
                        ("**", remaining.bold), ("__", remaining.bold),
                    ]
                    guard let marker = markers.first(where: { marker, enabled in
                        let length = (marker as NSString).length
                        let location = direction < 0 ? edge - length : edge
                        return enabled && location >= 0 && location + length <= text.length
                            && text.substring(with: NSRange(location: location, length: length)) == marker
                    })?.0 else { break }
                    let length = (marker as NSString).length
                    let location = direction < 0 ? edge - length : edge
                    storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: location, length: length))
                    edge = direction < 0 ? location : edge + length
                    if marker.contains("~") { remaining.strike = false }
                    else if length == 1 { remaining.italic = false }
                    else { remaining.bold = false }
                }
            }
        }
    }
}

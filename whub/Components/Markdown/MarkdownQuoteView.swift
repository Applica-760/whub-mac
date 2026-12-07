import AppKit
import SwiftUI

final class MarkdownQuoteView: NSView {
    static let ruleWidth: CGFloat = 3
    static let textPadding: CGFloat = 14
    static var ruleColor: NSColor { NSColor.secondaryLabelColor.withAlphaComponent(0.5) }

    init(frame: NSRect, colorScheme: ColorScheme) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Self.ruleColor.cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

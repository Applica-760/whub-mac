import AppKit
import Foundation
import WhubCore

@MainActor
func waitForEditorTest(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw SSHError.timedOut }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
func textViews(in view: NSView) -> [NSTextView] {
    let current = (view as? NSTextView).map { [$0] } ?? []
    return current + view.subviews.flatMap { textViews(in: $0) }
}

import AppKit
import SwiftUI

final class TabPaneFocus {
    weak var view: NSView?

    func activate() {
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return }
        view.window?.makeFirstResponder(view)
    }

    func contains(_ window: NSWindow) -> Bool {
        guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor,
              let responder = window.firstResponder as? NSView else { return false }
        if responder === view { return true }
        let rect = view.convert(responder.bounds.intersection(responder.visibleRect), from: responder)
        return !rect.isEmpty && view.bounds.intersection(view.visibleRect).insetBy(dx: -1, dy: -1).contains(rect)
    }
}

struct TabPaneFocusView: NSViewRepresentable {
    let focus: TabPaneFocus
    var activatesOnClick = true
    var onScrollWheel: ((NSEvent) -> Bool)? = nil
    var onKeyDown: ((NSEvent) -> Bool)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FocusView {
        let view = FocusView()
        view.onScrollWheel = onScrollWheel
        view.onKeyDown = onKeyDown
        focus.view = view
        var events: NSEvent.EventTypeMask = activatesOnClick ? .leftMouseDown : []
        if onScrollWheel != nil { events.insert(.scrollWheel) }
        guard !events.isEmpty else { return view }
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: events) {
            [weak view] event in
            guard let view, let window = view.window,
                  event.window === window, !view.isHiddenOrHasHiddenAncestor,
                  view.bounds.intersection(view.visibleRect).contains(view.convert(event.locationInWindow, from: nil))
            else { return event }
            if event.type == .scrollWheel { return view.onScrollWheel?(event) == true ? nil : event }
            if view.onKeyDown != nil || !focus.contains(window) { window.makeFirstResponder(view) }
            return event
        }
        return view
    }

    func updateNSView(_ view: FocusView, context: Context) {
        focus.view = view
        view.onScrollWheel = onScrollWheel
        view.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ view: FocusView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Coordinator {
        var monitor: Any?
    }

    final class FocusView: NSView {
        var onScrollWheel: ((NSEvent) -> Bool)?
        var onKeyDown: ((NSEvent) -> Bool)?

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func keyDown(with event: NSEvent) {
            if onKeyDown?(event) != true { super.keyDown(with: event) }
        }
    }
}

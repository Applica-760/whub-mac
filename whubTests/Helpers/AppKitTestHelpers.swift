import AppKit
import Testing

@MainActor
final class TestKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
func sendCommandKey(_ key: String, code: UInt16, to window: NSWindow) throws {
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: .command,
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: key,
        charactersIgnoringModifiers: key,
        isARepeat: false,
        keyCode: code
    ))
    NSApplication.shared.sendEvent(event)
}

@MainActor
func findViews<T: NSView>(in view: NSView, of type: T.Type) -> [T] {
    let current = (view as? T).map { [$0] } ?? []
    return current + view.subviews.flatMap { findViews(in: $0, of: type) }
}

@MainActor
func testImage() throws -> NSImage {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 2,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    let image = NSImage(size: NSSize(width: 2, height: 2))
    image.addRepresentation(bitmap)
    return image
}

import AppKit
import SwiftUI
import XCTest

final class MarkdownUITests: XCTestCase {
    // MD-F-006：コードブロックにコピーボタンを表示する
    @MainActor
    func testShowsCodeBlockCopyButton() throws {
        _ = try launchMarkdownAndWaitForCopyButton()
    }

    // MD-F-012：コードブロックのコピーボタンを押すと、コードがクリップボードに入る
    @MainActor
    func testCopiesCodeBlockToPasteboard() throws {
        let (_, copyButton) = try launchMarkdownAndWaitForCopyButton()

        try withRestoredPasteboard { pasteboard in
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.setString("Before copying", forType: .string))
            copyButton.click()

            // MD-F-012 基準：ボタンを押すと、クリップボードの内容がコード本文に置き換わる
            let copied = pasteboard.string(forType: .string)
            let code = "let value = 1"
            XCTAssertTrue(copied == code || copied == code + "\n", "The pasteboard should contain the code text")
        }
    }

    // MD-F-013：コピーボタンにカーソルを合わせた間だけ背景色を表示する
    @MainActor
    func testShowsCopyButtonBackgroundOnlyWhileHovered() throws {
        let (window, copyButton) = try launchMarkdownAndWaitForCopyButton()

        let away = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        away.hover()
        let normal = try copyButtonBackgroundColors(in: window, button: copyButton)
        copyButton.hover()
        let hovered = try copyButtonBackgroundColors(in: window, button: copyButton)
        away.hover()
        let restored = try copyButtonBackgroundColors(in: window, button: copyButton)

        // MD-F-013 基準：アイコンの両側はホバー中だけコードブロックの背景と異なる色になる
        XCTAssertEqual(normal.button, [normal.block, normal.block])
        XCTAssertTrue(hovered.button.allSatisfy { $0 != hovered.block },
                      "The copy button background should change when hovered")
        XCTAssertEqual(restored.button, [restored.block, restored.block])
    }

    // MD-F-014：コピー成功後、SF Symbolsのcheckmarkを3秒間表示して元のアイコンに戻す
    @MainActor
    func testShowsTemporaryCodeCopiedFeedback() throws {
        let (window, copyButton) = try launchMarkdownAndWaitForCopyButton()
        let normalLabel = "コードをコピー"
        XCTAssertEqual(copyButton.label, normalLabel)

        let renderer = ImageRenderer(content: Image(systemName: "checkmark")
            .font(.system(size: 16))
            .foregroundStyle(.black)
            .padding(4)
            .background(.white))
        renderer.scale = 2
        let reference = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let expectedShape = try iconShape(in: reference)
        let away = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

        try withRestoredPasteboard { _ in
            let clickStarted = ContinuousClock.now
            copyButton.click()
            let clickFinished = ContinuousClock.now
            away.hover()
            let screenshot = copyButton.screenshot()
            let actual = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
            let actualShape = try iconShape(in: actual)
            let similarity = Double(actualShape.intersection(expectedShape).count)
                / Double(actualShape.union(expectedShape).count)
            // MD-F-014 基準：クリック直後のボタンに枠のないcheckmarkが描かれる
            // 描画倍率やアンチエイリアスによる輪郭の差を許容する。
            if similarity < 0.45 {
                add(XCTAttachment(screenshot: screenshot))
                XCTFail("The copy button should draw checkmark (shape similarity: \(similarity))")
            }

            // MD-F-014 基準：クリック直後にコピー済みの状態になる
            guard copyButton.wait(for: \.label, toEqual: "コピー済み", timeout: 1) else {
                XCTFail("The copy button should indicate that the code was copied")
                return
            }

            // MD-F-014 基準：クリック開始から2秒より早く戻らず、クリック完了から4秒以内に戻る
            guard copyButton.wait(for: \.label, toEqual: normalLabel, timeout: 4) else {
                XCTFail("The copy button should return to its normal state")
                return
            }
            let restored = ContinuousClock.now
            XCTAssertGreaterThanOrEqual(clickStarted.duration(to: restored), .seconds(2))
            XCTAssertLessThanOrEqual(clickFinished.duration(to: restored), .seconds(4))
        }
    }

    private func iconShape(in image: NSBitmapImageRep) throws -> Set<Int> {
        let width = image.pixelsWide
        let height = image.pixelsHigh
        func luminance(x: Int, y: Int) throws -> CGFloat {
            let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray))
            return color.whiteComponent
        }

        let background = try luminance(x: 0, y: 0)
        var ink = Set<Int>()
        for y in 0..<height {
            for x in 0..<width where abs(try luminance(x: x, y: y) - background) > 0.3 {
                ink.insert(y * width + x)
            }
        }

        let columns = ink.map { $0 % width }
        let rows = ink.map { $0 / width }
        let left = try XCTUnwrap(columns.min(), "The copy icon should contain visible pixels")
        let top = try XCTUnwrap(rows.min())
        let inkWidth = try XCTUnwrap(columns.max()) - left + 1
        let inkHeight = try XCTUnwrap(rows.max()) - top + 1

        // 余白と表示倍率の差を除いて、輪郭を同じ解像度で比べる。
        let side = 16
        return Set((0..<(side * side)).filter { point in
            let x = left + (2 * (point % side) + 1) * inkWidth / (2 * side)
            let y = top + (2 * (point / side) + 1) * inkHeight / (2 * side)
            return ink.contains(y * width + x)
        })
    }

    @MainActor
    private func copyButtonBackgroundColors(in window: XCUIElement, button: XCUIElement) throws
        -> (button: [NSColor], block: NSColor) {
        let windowFrame = window.frame
        let buttonFrame = button.frame
        let image = try XCTUnwrap(NSBitmapImageRep(data: window.screenshot().pngRepresentation))
        let scaleX = CGFloat(image.pixelsWide) / windowFrame.width
        let scaleY = CGFloat(image.pixelsHigh) / windowFrame.height
        let centerX = buttonFrame.midX - windowFrame.minX
        let centerY = Int((buttonFrame.midY - windowFrame.minY) * scaleY)

        func color(at offset: CGFloat) throws -> NSColor {
            try XCTUnwrap(image.colorAt(x: Int((centerX + offset) * scaleX), y: centerY))
        }

        // 中央から左右8ptはアイコンの外側。左16ptのコードブロックの色と比較する。
        return try ([color(at: -8), color(at: 8)], color(at: -16))
    }

    @MainActor
    private func withRestoredPasteboard(_ test: (NSPasteboard) throws -> Void) throws {
        let pasteboard = NSPasteboard.general
        let previousItems = try (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                let data = try XCTUnwrap(item.data(forType: type))
                XCTAssertTrue(copy.setData(data, forType: type))
            }
            return copy
        }
        defer {
            pasteboard.clearContents()
            if !previousItems.isEmpty { XCTAssertTrue(pasteboard.writeObjects(previousItems)) }
        }

        try test(pasteboard)
    }

    @MainActor
    private func launchMarkdownAndWaitForCopyButton() throws -> (XCUIElement, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "markdown"
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }

        let window = app.windows["Markdown UI Test"]
        let copyButton = window.buttons["markdown.code.copy"]
        let hittable = copyButton.wait(for: \.isHittable, toEqual: true, timeout: 5)
        return (window, try XCTUnwrap(hittable ? copyButton : nil, "The code block copy button is not hittable"))
    }
}

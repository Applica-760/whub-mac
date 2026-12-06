import AppKit
import XCTest

final class MarkdownUITests: XCTestCase {
    // MD-F-006：コードブロックにコピーボタンを表示する
    @MainActor
    func testShowsCodeBlockCopyButton() {
        let app = launchMarkdownApp()
        defer { app.terminate() }

        let copyButton = app.windows["Markdown UI Test"].buttons["markdown.code.copy"]
        XCTAssertTrue(copyButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    // MD-F-012：コードブロックのコピーボタンを押すと、コードがクリップボードに入る
    @MainActor
    func testCopiesCodeBlockToPasteboard() throws {
        let app = launchMarkdownApp()
        defer { app.terminate() }

        let copyButton = app.windows["Markdown UI Test"].buttons["markdown.code.copy"]
        guard copyButton.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("The code block copy button is not hittable")
            return
        }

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

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Before copying", forType: .string))
        copyButton.click()

        // MD-F-012 基準：ボタンを押すと、クリップボードの内容がコード本文に置き換わる
        let copied = pasteboard.string(forType: .string)
        let code = "let value = 1"
        XCTAssertTrue(copied == code || copied == code + "\n", "The pasteboard should contain the code text")
    }

    @MainActor
    private func launchMarkdownApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--markdown-ui-test"]
        app.launch()
        return app
    }
}

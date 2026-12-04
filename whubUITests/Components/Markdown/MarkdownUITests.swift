import XCTest

// MD-F-012：コードブロックのコピーボタンを押すと、コードがクリップボードに入る
// 未作成：要求の文言は未合意
final class MarkdownUITests: XCTestCase {
    // MD-F-006：コードブロックにコピーボタンを表示する
    @MainActor
    func testShowsCodeBlockCopyButton() {
        let app = XCUIApplication()
        app.launchArguments = ["--markdown-ui-test"]
        app.launch()
        defer { app.terminate() }

        let copyButton = app.windows["Markdown UI Test"].buttons["markdown.code.copy"]
        XCTAssertTrue(copyButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
}

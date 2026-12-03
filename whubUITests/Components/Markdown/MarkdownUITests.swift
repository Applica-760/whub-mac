import XCTest

final class MarkdownUITests: XCTestCase {
    // MD-F-006：コードブロックにコピーボタンを表示する
    // - 前提：コードブロックを含むMarkdownがある
    // - 操作：Markdownを表示する
    // - 期待結果：コードブロックに対応するコピーボタンが表示される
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

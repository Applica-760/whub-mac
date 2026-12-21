import XCTest

final class PDFUITests: XCTestCase {
    // PDF-F-020・028：取得失敗の説明とリロードを表示し、クリックで同じPDFを開ける。
    @MainActor
    func testRemotePDFFailureCanBeRetriedFromTheEditor() {
        let window = launchPDFWindow()
        let open = window.buttons["retry.pdf"]
        guard open.waitForExistence(timeout: 5) else {
            XCTFail("リモートPDFのテストウインドウを準備できませんでした")
            return
        }
        open.click()

        let error = window.staticTexts["PDF fixture request failed"]
        let retry = window.buttons["リロード"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        guard retry.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("取得に失敗したPDFのリロードボタンを操作できません")
            return
        }
        retry.click()

        let singlePage = window.descendants(matching: .any)["単ページ"].firstMatch
        XCTAssertTrue(singlePage.waitForExistence(timeout: 5))
        XCTAssertFalse(error.exists)
        XCTAssertFalse(retry.exists)
    }

    // PDF-F-021・023：取得後の破損・ロックは取得失敗とは異なる説明を表示する。
    @MainActor
    func testDownloadedUnreadablePDFsShowDistinctMessages() {
        let window = launchPDFWindow()
        let corrupt = window.buttons["corrupt.pdf"]
        guard corrupt.waitForExistence(timeout: 5) else {
            XCTFail("リモートPDFのテストウインドウを準備できませんでした")
            return
        }
        let corruptMessage = window.staticTexts["PDFが破損しているため開けません"]
        let lockedMessage = window.staticTexts["このPDFはパスワードでロックされています"]
        let retry = window.buttons["リロード"]
        corrupt.click()
        XCTAssertTrue(corruptMessage.waitForExistence(timeout: 5))
        XCTAssertFalse(retry.exists)

        window.buttons["locked.pdf"].click()
        XCTAssertTrue(lockedMessage.waitForExistence(timeout: 5))
        XCTAssertFalse(corruptMessage.exists)
        XCTAssertFalse(retry.exists)
    }

    @MainActor
    private func launchPDFWindow() -> XCUIElement {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "pdf"
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }
        return app.windows["PDF UI Test"]
    }
}

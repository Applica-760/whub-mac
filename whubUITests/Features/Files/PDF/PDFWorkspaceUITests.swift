import XCTest

final class PDFWorkspaceUITests: PDFUITestCase {
    // PDF-F-011：通常のFiles画面でも、横長PDFの本文をクリックしてから矢印で移動できる。
    @MainActor
    func testLandscapePDFArrowsInTheFilesWorkspace() throws {
        let window = try openLandscapePDFInFiles()
        let body = window.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.55))
        body.click()
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        let secondPageNumber = window.staticTexts["workspace-page-2"]
        if !secondPageNumber.waitForExistence(timeout: 5) {
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTFail("Filesで本文をクリックした後、→を押しても2ページ目に移動しませんでした")
            return
        }

        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["workspace-page-1"].waitForExistence(timeout: 5))
    }

    // PDF-F-013：ツリーがフォーカスを持つと、矢印はツリーに作用し、PDFは移動しない。
    @MainActor
    func testArrowsInTheFilesTreeLeaveThePDFInPlace() throws {
        let window = try openLandscapePDFInFiles()
        let folder = window.outlines.staticTexts["fixtures"].firstMatch
        let child = window.outlines.staticTexts["child.txt"].firstMatch
        let first = window.staticTexts["workspace-page-1"]
        folder.click()
        if child.exists {
            window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        }
        XCTAssertFalse(child.exists)
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        XCTAssertTrue(first.exists)
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertFalse(child.exists)
        XCTAssertTrue(first.exists)
    }

    @MainActor
    private func openLandscapePDFInFiles() throws -> XCUIElement {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("whub-pdf-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: workspace) }
        let window = launchPDFWindow(workspace: workspace)
        let file = window.outlines.staticTexts["landscape.pdf"].firstMatch
        _ = try XCTUnwrap(file.wait(for: \.isHittable, toEqual: true, timeout: 5) ? file : nil,
                          "Filesツリーに横長PDFが表示されていません")
        file.click()
        window.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        let first = window.staticTexts["workspace-page-1"]
        _ = try XCTUnwrap(first.waitForExistence(timeout: 5) ? first : nil, "Filesから横長PDFを開けませんでした")
        return window
    }
}

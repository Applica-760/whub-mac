import XCTest

final class PDFDisplayModeUITests: PDFUITestCase {
    // PDF-F-005・014：同じ見開きを読むだけなら、単ページに戻っても右ページを維持する。
    @MainActor
    func testManualSpreadRoundTripPreservesTheRightPage() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        scroll.scroll(byDeltaX: 0, deltaY: -1_450)
        let current = window.staticTexts["4 / 5"]
        _ = try XCTUnwrap(current.waitForExistence(timeout: 5) ? current : nil)

        try selectPDFMode("見開き", in: window)
        try assertFacingPages(3, 4, in: scroll)
        XCTAssertTrue(page(4, in: scroll).frame.contains(CGPoint(x: page(4, in: scroll).frame.midX, y: scroll.frame.midY)))
        try selectPDFMode("単ページ", in: window)

        XCTAssertTrue(current.waitForExistence(timeout: 5))
        let fourth = page(4, in: scroll)
        XCTAssertLessThan(fourth.frame.minY, scroll.frame.midY)
        XCTAssertGreaterThan(fourth.frame.maxY, scroll.frame.midY)
    }

    // PDF-F-015：見開きの組を移動してから単ページに戻すと、移動先の左ページを表示する。
    @MainActor
    func testReturningToSinglePageAfterSpreadNavigationShowsItsLeftPage() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        try selectPDFMode("見開き", in: window)
        page(1, in: scroll).click()
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        try assertFacingPages(3, 4, in: scroll)

        try selectPDFMode("単ページ", in: window)
        XCTAssertTrue(window.staticTexts["3 / 5"].waitForExistence(timeout: 5))
        let third = page(3, in: scroll)
        XCTAssertLessThan(third.frame.minY, scroll.frame.midY)
        XCTAssertGreaterThan(third.frame.maxY, scroll.frame.midY)
    }

    // PDF-F-027：タブを切り替えても手動モードと表紙設定を保持し、閉じると表紙を初期化する。
    @MainActor
    func testPDFTabKeepsSpreadAndCoverUntilClosed() throws {
        let window = launchPDFWindow()
        _ = try openMultiPagePDF(in: window)
        try selectPDFMode("見開き", in: window)
        let cover = window.checkBoxes["表紙あり"]
        cover.click()
        XCTAssertEqual(cover.value as? Int, 1)

        _ = try openMultiPagePDF("six-pages.pdf", in: window)
        XCTAssertTrue(window.staticTexts["1 / 6"].waitForExistence(timeout: 5))
        let original = window.scrollViews.buttons["pages.pdf"].firstMatch
        _ = try XCTUnwrap(original.wait(for: \.isHittable, toEqual: true, timeout: 5) ? original : nil)
        original.click()
        XCTAssertTrue(cover.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(cover.value as? Int, 1)

        let close = window.buttons["Close pages.pdf"]
        close.click()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        _ = try openMultiPagePDF(in: window)
        try selectPDFMode("見開き", in: window)
        XCTAssertEqual(cover.value as? Int, 0)
    }

    // PDF-F-003・027：初回とタブを閉じて開き直した後は自動になる。
    @MainActor
    func testAutomaticPDFModeIsSelectedOnFirstOpenAndReopen() throws {
        let window = launchPDFWindow(testsAutomaticMode: true)
        _ = try openMultiPagePDF(in: window)
        assertAutomaticPDFModeSelected(in: window)

        try selectPDFMode("単ページ", in: window)
        let close = window.buttons["Close pages.pdf"]
        close.click()
        _ = try XCTUnwrap(close.waitForNonExistence(timeout: 5) ? true : nil)
        _ = try openMultiPagePDF(in: window)
        assertAutomaticPDFModeSelected(in: window)
    }

    // PDF-F-004・014：自動切り替えの往復で、読んでいた右ページを維持する。
    @MainActor
    func testAutomaticPDFWidthRoundTripPreservesReadingPage() throws {
        let window = launchPDFWindow(testsAutomaticMode: true)
        let constrain = window.checkBoxes["Constrain PDF width"]
        constrain.click()
        let scroll = try openMultiPagePDF(in: window)
        let narrowWidth = scroll.frame.width
        let current = window.staticTexts["4 / 5"]
        scroll.scroll(byDeltaX: 0, deltaY: -1_450)
        _ = try XCTUnwrap(current.waitForExistence(timeout: 5) ? current : nil)

        constrain.click()
        XCTAssertGreaterThan(scroll.frame.width, narrowWidth)
        try assertFacingPages(3, 4, in: scroll)
        let fourth = page(4, in: scroll)
        XCTAssertLessThan(fourth.frame.minY, scroll.frame.midY)
        XCTAssertGreaterThan(fourth.frame.maxY, scroll.frame.midY)

        constrain.click()
        XCTAssertEqual(scroll.frame.width, narrowWidth, accuracy: 2)
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertLessThan(fourth.frame.minY, scroll.frame.midY)
        XCTAssertGreaterThan(fourth.frame.maxY, scroll.frame.midY)
    }

    // PDF-F-004：ウィンドウ幅が同じでも、インスペクタの開閉でPDF領域の幅が変わる。
    @MainActor
    func testAutomaticPDFLayoutUsesContentWidthWhenInspectorToggles() throws {
        let window = launchPDFWindow(testsAutomaticMode: true)
        let scroll = try openMultiPagePDF(in: window)
        let windowWidth = window.frame.width
        let widePDFWidth = scroll.frame.width
        let inspector = window.checkBoxes["PDF test inspector"]
        let inspectorContent = window.staticTexts["PDF inspector content"]
        inspector.click()
        _ = try XCTUnwrap(inspectorContent.waitForExistence(timeout: 5) ? inspectorContent : nil)
        XCTAssertEqual(window.frame.width, windowWidth, accuracy: 2)
        XCTAssertLessThan(scroll.frame.width, widePDFWidth)
        XCTAssertTrue(window.staticTexts["1 / 5"].exists)

        inspector.click()
        _ = try XCTUnwrap(inspectorContent.waitForNonExistence(timeout: 5) ? true : nil)
        XCTAssertEqual(window.frame.width, windowWidth, accuracy: 2)
        XCTAssertEqual(scroll.frame.width, widePDFWidth, accuracy: 2)
        try assertFacingPages(1, 2, in: scroll)
    }

    // PDF-F-005：手動指定は幅に追随せず、自動に戻した時点の幅で再判定する。
    @MainActor
    func testManualPDFModesIgnoreWidthUntilAutomaticModeIsSelected() throws {
        let window = launchPDFWindow(testsAutomaticMode: true)
        let scroll = try openMultiPagePDF(in: window)
        let constrain = window.checkBoxes["Constrain PDF width"]
        try selectPDFMode("見開き", in: window)
        constrain.click()
        try assertFacingPages(1, 2, in: scroll)

        try selectPDFMode("単ページ", in: window)
        constrain.click()
        XCTAssertTrue(window.staticTexts["1 / 5"].waitForExistence(timeout: 5))

        let automatic = window.descendants(matching: .any)["自動"].firstMatch
        _ = try XCTUnwrap(automatic.wait(for: \.isHittable, toEqual: true, timeout: 5) ? automatic : nil,
                          "手動指定から自動に戻す操作がありません")
        automatic.click()
        try assertFacingPages(1, 2, in: scroll)
    }

    @MainActor
    private func assertAutomaticPDFModeSelected(in window: XCUIElement,
                                                file: StaticString = #filePath, line: UInt = #line) {
        let automatic = window.descendants(matching: .any)["自動"].firstMatch
        guard automatic.waitForExistence(timeout: 5) else {
            XCTFail("PDFの表示モードに自動がありません", file: file, line: line)
            return
        }
        XCTAssertTrue(automatic.isSelected || (automatic.value as? Int) == 1,
                      "PDFの自動表示モードが選択されていません", file: file, line: line)
    }
}

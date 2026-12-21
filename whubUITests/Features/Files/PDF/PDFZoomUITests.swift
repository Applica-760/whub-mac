import XCTest

final class PDFZoomUITests: PDFUITestCase {
    // PDF-F-016：⌘スクロールで拡大・縮小し、⌘を離すと倍率を変えずにスクロールする。
    @MainActor
    func testCommandScrollZoomsAndUnmodifiedScrollMovesThePDF() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        try selectPDFMode("単ページ", in: window)
        let first = page(1, in: scroll)
        let initialWidth = first.frame.width
        let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))

        XCUIElement.perform(withKeyModifiers: .command) {
            center.scroll(byDeltaX: 0, deltaY: 120)
        }
        try assertPDFPage(first, "⌘スクロールで拡大しませんでした") { $0.width > initialWidth + 1 }
        let enlargedWidth = first.frame.width
        XCUIElement.perform(withKeyModifiers: .command) {
            center.scroll(byDeltaX: 0, deltaY: -120)
        }
        try assertPDFPage(first, "逆方向の⌘スクロールで縮小しませんでした") { $0.width < enlargedWidth - 1 }

        let widthAfterZoom = first.frame.width
        let topAfterZoom = first.frame.minY
        center.scroll(byDeltaX: 0, deltaY: -80)
        try assertPDFPage(first, "⌘を離しても通常スクロールに戻りませんでした") { $0.minY < topAfterZoom - 1 }
        XCTAssertEqual(first.frame.width, widthAfterZoom, accuracy: 1)
    }

    @MainActor
    func testCommandZoomDoesNotAddMarginsFromAWiderPage() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF("mixed-sizes.pdf", in: window)
        try selectPDFMode("単ページ", in: window)
        let slide = page(1, in: scroll)
        let width = scroll.frame.width
        let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))

        XCUIElement.perform(withKeyModifiers: .command) {
            center.scroll(byDeltaX: 0, deltaY: 240)
        }
        try assertPDFPage(slide, "スライドが表示領域より広くなるまで拡大できませんでした") { $0.width > width }
        let slideFrame = slide.frame
        let viewport = scroll.frame
        XCTAssertLessThanOrEqual(slideFrame.minX - viewport.minX, 16, "拡大したスライドの左側に余分な余白があります")
        XCTAssertLessThanOrEqual(viewport.maxX - slideFrame.maxX, 16, "拡大したスライドの右側に余分な余白があります")
    }

    // PDF-F-017・018：倍率ボタンで拡大・縮小し、全体表示で現在の単ページを収める。
    @MainActor
    func testZoomButtonsResizeAndFitTheCurrentSinglePage() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        try selectPDFMode("単ページ", in: window)
        scroll.scroll(byDeltaX: 0, deltaY: -480)
        let current = window.staticTexts["2 / 5"]
        _ = try XCTUnwrap(current.waitForExistence(timeout: 5) ? current : nil)
        let second = page(2, in: scroll)
        let initialWidth = second.frame.width

        try pdfControl("拡大", in: window).click()
        try assertPDFPage(second, "拡大ボタンでページが拡大しませんでした") { $0.width > initialWidth + 1 }
        let enlargedWidth = second.frame.width
        try pdfControl("縮小", in: window).click()
        try assertPDFPage(second, "縮小ボタンでページが縮小しませんでした") { $0.width < enlargedWidth - 1 }

        try pdfControl("拡大", in: window).click()
        try pdfControl("全体表示", in: window).click()
        try assertPDFPage(second, "全体表示で2ページ目がPDF領域に収まりませんでした") {
            scroll.frame.insetBy(dx: -2, dy: -2).contains($0)
        }
        XCTAssertTrue(current.exists)
    }

    // PDF-F-018：見開きの全体表示では、現在の組の左右両ページを収める。
    @MainActor
    func testFitContainsBothPagesOfTheCurrentSpread() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        try selectPDFMode("見開き", in: window)
        scroll.scroll(byDeltaX: 0, deltaY: -480)
        try assertFacingPages(3, 4, in: scroll)
        let left = page(3, in: scroll)
        let right = page(4, in: scroll)
        let initialWidth = left.frame.width

        let fit = try pdfControl("全体表示", in: window)
        try pdfControl("拡大", in: window).click()
        try assertPDFPage(left, "全体表示の前に見開きを拡大できませんでした") { $0.width > initialWidth + 1 }
        fit.click()
        try assertFacingPages(3, 4, in: scroll)
        try assertPDFPage(left, "見開きの左右ページが同時にPDF領域に収まりませんでした") {
            right.exists && scroll.frame.insetBy(dx: -2, dy: -2).contains($0.union(right.frame))
        }
    }

    @MainActor
    private func pdfControl(_ name: String, in window: XCUIElement,
                            file: StaticString = #filePath, line: UInt = #line) throws -> XCUIElement {
        let control = window.buttons[name]
        return try XCTUnwrap(control.wait(for: \.isHittable, toEqual: true, timeout: 5) ? control : nil,
                             "PDFの\(name)ボタンがありません", file: file, line: line)
    }

    @MainActor
    private func assertPDFPage(_ page: XCUIElement, _ message: String,
                               file: StaticString = #filePath, line: UInt = #line,
                               matches: @escaping (CGRect) -> Bool) throws {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            page.exists && matches(page.frame)
        }, object: nil)
        _ = try XCTUnwrap(XCTWaiter.wait(for: [expected], timeout: 3) == .completed ? true : nil,
                          message, file: file, line: line)
    }
}

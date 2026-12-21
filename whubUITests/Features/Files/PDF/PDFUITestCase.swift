import XCTest

class PDFUITestCase: XCTestCase {
    @MainActor
    func selectPDFMode(_ name: String, in window: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let mode = window.descendants(matching: .any)[name].firstMatch
        _ = try XCTUnwrap(mode.wait(for: \.isHittable, toEqual: true, timeout: 5) ? mode : nil,
                          "\(name)に切り替えられません", file: file, line: line)
        mode.click()
    }

    @MainActor
    func assertFacingPages(_ left: Int, _ right: Int, in scroll: XCUIElement,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let lhs = page(left, in: scroll)
        let rhs = page(right, in: scroll)
        let facing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard lhs.exists, rhs.exists else { return false }
            return abs(lhs.frame.minY - rhs.frame.minY) <= 2 && lhs.frame.maxX < rhs.frame.minX
                && lhs.frame.intersects(scroll.frame) && rhs.frame.intersects(scroll.frame)
        }, object: nil)
        _ = try XCTUnwrap(XCTWaiter.wait(for: [facing], timeout: 3) == .completed ? true : nil,
                          "\(left)・\(right)ページ目が左から同じ組に並んでいません", file: file, line: line)
    }

    @MainActor
    func page(_ number: Int, in scroll: XCUIElement) -> XCUIElement {
        scroll.descendants(matching: .any)["ページ \(number)"].firstMatch
    }

    @MainActor
    func openMultiPagePDF(_ name: String = "pages.pdf", in window: XCUIElement) throws -> XCUIElement {
        let open = window.buttons[name].firstMatch
        _ = try XCTUnwrap(open.waitForExistence(timeout: 5) ? open : nil, "PDFテストウインドウを準備できませんでした")
        open.click()
        return try multiPageScroll(in: window)
    }

    @MainActor
    func multiPageScroll(in window: XCUIElement) throws -> XCUIElement {
        let page = window.descendants(matching: .any)["ページ 1"].firstMatch
        _ = try XCTUnwrap(page.waitForExistence(timeout: 5) ? page : nil, "PDFの1ページ目が表示されていません")
        let frame = page.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return try XCTUnwrap(window.scrollViews.allElementsBoundByIndex.first { $0.frame.contains(center) },
                             "PDFのスクロール領域が表示されていません")
    }

    @MainActor
    func launchPDFWindow(workspace: URL? = nil, testsAutomaticMode: Bool = false) -> XCUIElement {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "pdf"
        app.launchEnvironment["WHUB_PDF_TEST_WORKSPACE"] = workspace?.path
        app.launchEnvironment["WHUB_PDF_TEST_AUTO"] = testsAutomaticMode ? "1" : nil
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }
        return app.windows["PDF UI Test"]
    }
}

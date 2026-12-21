import XCTest

final class PDFNavigationUITests: PDFUITestCase {
    // PDF-F-010：単ページの表示領域中央が属するページ番号を表示する。
    @MainActor
    func testPageNumberFollowsTheViewportCenter() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        guard window.staticTexts["1 / 5"].waitForExistence(timeout: 5) else {
            XCTFail("単ページの現在ページ番号が表示されていません")
            return
        }
        scroll.scroll(byDeltaX: 0, deltaY: -1_000)
        let thirdPageNumber = window.staticTexts["3 / 5"]
        _ = try XCTUnwrap(thirdPageNumber.waitForExistence(timeout: 5) ? thirdPageNumber : nil)

        // PDF-F-025：ページ間の余白では直前のページを現在位置とする。
        let second = page(2, in: scroll)
        let third = page(3, in: scroll)
        scroll.scroll(byDeltaX: 0, deltaY: scroll.frame.midY + 4 - third.frame.minY)
        XCTAssertTrue(window.staticTexts["2 / 5"].waitForExistence(timeout: 5))
        XCTAssertLessThan(second.frame.maxY, scroll.frame.midY)
        XCTAssertGreaterThan(third.frame.minY, scroll.frame.midY)
    }

    // PDF-F-011：本文にフォーカスすると、左右の矢印で隣のページの先頭に移動する。
    @MainActor
    func testFocusedPDFArrowsMoveToTheAdjacentPageStart() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        scroll.scroll(byDeltaX: 0, deltaY: -1_000)
        guard window.staticTexts["3 / 5"].waitForExistence(timeout: 5) else {
            XCTFail("3ページ目までスクロールできませんでした")
            return
        }
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        try assertPageStart(4, in: scroll, window: window)
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        try assertPageStart(3, in: scroll, window: window)
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        try assertPageStart(2, in: scroll, window: window)
    }

    @MainActor
    func testFocusedPDFArrowsMoveBetweenSpreadsWithoutCover() throws {
        try assertSpreadNavigation(showsCover: false, secondRow: 3, lastRow: 5)
    }

    @MainActor
    func testFocusedPDFArrowsMoveBetweenSpreadsWithCover() throws {
        try assertSpreadNavigation(showsCover: true, secondRow: 2, lastRow: 4)
    }

    // PDF-F-009・010・013・025：組間で止まれ、余白の直前の組を起点とする。
    @MainActor
    func testSpreadScrollStopsInTheGapAndOutsideArrowsLeaveItInPlace() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF("six-pages.pdf", in: window)
        try selectPDFMode("見開き", in: window)
        scroll.scroll(byDeltaX: 0, deltaY: -800)
        try assertFacingPages(3, 4, in: scroll)
        try assertFacingPages(5, 6, in: scroll)
        let third = page(3, in: scroll)
        let fifth = page(5, in: scroll)
        scroll.scroll(byDeltaX: 0, deltaY: scroll.frame.midY + 4 - fifth.frame.minY)
        let nextTop = fifth.frame.minY
        XCTAssertLessThan(third.frame.maxY, scroll.frame.midY)
        XCTAssertGreaterThan(nextTop, scroll.frame.midY)

        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).click()
        let field = window.textFields["PDF外の入力欄"]
        field.click()
        field.typeText("ab")
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        field.typeText("x")
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        field.typeText("y")
        XCTAssertEqual(field.value as? String, "axby")
        XCTAssertEqual(fifth.frame.minY, nextTop, accuracy: 2)

        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).click()
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        try assertPageTop(5, in: scroll)
    }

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

    // PDF-F-013：PDF外の入力欄の矢印入力ではPDFの位置を変えない。
    @MainActor
    func testArrowsInAnOutsideInputLeaveThePDFInPlace() throws {
        let window = launchPDFWindow()
        let field = window.textFields["PDF外の入力欄"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
        field.click()
        window.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        let scroll = try multiPageScroll(in: window)

        // 初回表示は既存の入力フォーカスを奪わない。
        window.typeKey("a", modifierFlags: [])
        XCTAssertEqual(field.value as? String, "a")
        scroll.scroll(byDeltaX: 0, deltaY: -1_000)
        XCTAssertTrue(window.staticTexts["3 / 5"].waitForExistence(timeout: 5))
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let top = page(3, in: scroll).frame.minY

        field.click()
        field.typeText("b")
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        field.typeText("x")
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        field.typeText("y")

        XCTAssertEqual(field.value as? String, "axby")
        XCTAssertTrue(window.staticTexts["3 / 5"].exists)
        XCTAssertEqual(page(3, in: scroll).frame.minY, top, accuracy: 2)
    }

    // PDF-F-026：先頭から←、末尾から→では本文にフォーカスしていても動かない。
    @MainActor
    func testOutwardArrowsLeaveBothDocumentEndsInPlace() throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.click()

        let first = page(1, in: scroll)
        let firstTop = first.frame.minY
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["1 / 5"].exists)
        XCTAssertEqual(first.frame.minY, firstTop, accuracy: 2)
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        try assertPageStart(2, in: scroll, window: window)

        scroll.scroll(byDeltaX: 0, deltaY: -4_000)
        XCTAssertTrue(window.staticTexts["5 / 5"].waitForExistence(timeout: 5))
        let last = page(5, in: scroll)
        let lastTop = last.frame.minY
        window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(window.staticTexts["5 / 5"].exists)
        XCTAssertEqual(last.frame.minY, lastTop, accuracy: 2)
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        try assertPageStart(4, in: scroll, window: window)
    }

    @MainActor
    private func assertSpreadNavigation(showsCover: Bool, secondRow: Int, lastRow: Int,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        try selectPDFMode("見開き", in: window, file: file, line: line)
        if showsCover {
            window.checkBoxes["表紙あり"].click()
        }

        let first = page(1, in: scroll)
        let second = page(2, in: scroll)
        _ = try XCTUnwrap(second.waitForExistence(timeout: 5) ? second : nil,
                          "見開き表示で2ページ目が見つかりません", file: file, line: line)
        if showsCover {
            XCTAssertGreaterThan(second.frame.minY, first.frame.minY, file: file, line: line)
        } else {
            try assertFacingPages(1, 2, in: scroll, file: file, line: line)
        }

        first.click()
        let firstTop = first.frame.minY
        window.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(first.frame.minY, firstTop, accuracy: 2, file: file, line: line)
        for (key, destination) in [(XCUIKeyboardKey.rightArrow, secondRow), (.rightArrow, lastRow),
                                   (.leftArrow, secondRow), (.leftArrow, 1)] {
            window.typeKey(key.rawValue, modifierFlags: [])
            try assertPageTop(destination, in: scroll, file: file, line: line)
            if key == .rightArrow && (destination == secondRow || showsCover) {
                try assertFacingPages(destination, destination + 1, in: scroll, file: file, line: line)
            }
            if key == .rightArrow && destination == lastRow {
                window.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
                try assertPageTop(lastRow, in: scroll, file: file, line: line)
            }
        }
        if showsCover {
            window.checkBoxes["表紙あり"].click()
            try assertFacingPages(1, 2, in: scroll, file: file, line: line)
        }
    }

    @MainActor
    private func assertPageTop(_ number: Int, in scroll: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let element = page(number, in: scroll)
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && abs(element.frame.minY - scroll.frame.minY) <= 2
        }, object: nil)
        _ = try XCTUnwrap(XCTWaiter.wait(for: [aligned], timeout: 3) == .completed ? true : nil,
                          "\(number)ページ目が表示領域の先頭にありません", file: file, line: line)
    }

    @MainActor
    private func assertPageStart(_ page: Int, in scroll: XCUIElement, window: XCUIElement,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let current = window.staticTexts["\(page) / 5"]
        _ = try XCTUnwrap(current.waitForExistence(timeout: 5) ? current : nil,
                          "\(page)ページ目には移動しませんでした", file: file, line: line)
        let element = self.page(page, in: scroll)
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(element.frame.minY, scroll.frame.minY, accuracy: 2, file: file, line: line)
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

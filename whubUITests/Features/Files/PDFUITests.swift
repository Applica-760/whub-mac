import XCTest

final class PDFUITests: XCTestCase {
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
    private func assertSpreadNavigation(showsCover: Bool, secondRow: Int, lastRow: Int,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        let window = launchPDFWindow()
        let scroll = try openMultiPagePDF(in: window)
        let spread = window.descendants(matching: .any)["見開き"].firstMatch
        _ = try XCTUnwrap(spread.wait(for: \.isHittable, toEqual: true, timeout: 5) ? spread : nil,
                          "見開き表示に切り替えられません", file: file, line: line)
        spread.click()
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
            XCTAssertEqual(second.frame.minY, first.frame.minY, accuracy: 2, file: file, line: line)
        }

        first.click()
        for (key, destination) in [(XCUIKeyboardKey.rightArrow, secondRow), (.rightArrow, lastRow),
                                   (.leftArrow, secondRow), (.leftArrow, 1)] {
            window.typeKey(key.rawValue, modifierFlags: [])
            let element = page(destination, in: scroll)
            let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && abs(element.frame.minY - scroll.frame.minY) <= 2
            }, object: nil)
            guard XCTWaiter.wait(for: [aligned], timeout: 3) == .completed else {
                XCTFail("\(destination)ページ目を含む見開きの先頭に移動しませんでした", file: file, line: line)
                return
            }
        }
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
    private func page(_ number: Int, in scroll: XCUIElement) -> XCUIElement {
        scroll.descendants(matching: .any)["ページ \(number)"].firstMatch
    }

    @MainActor
    private func openMultiPagePDF(in window: XCUIElement) throws -> XCUIElement {
        let open = window.buttons["pages.pdf"]
        _ = try XCTUnwrap(open.waitForExistence(timeout: 5) ? open : nil, "PDFテストウインドウを準備できませんでした")
        open.click()
        return try multiPageScroll(in: window)
    }

    @MainActor
    private func multiPageScroll(in window: XCUIElement) throws -> XCUIElement {
        let page = window.descendants(matching: .any)["ページ 1"].firstMatch
        _ = try XCTUnwrap(page.waitForExistence(timeout: 5) ? page : nil, "PDFの1ページ目が表示されていません")
        let frame = page.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return try XCTUnwrap(window.scrollViews.allElementsBoundByIndex.first { $0.frame.contains(center) },
                             "PDFのスクロール領域が表示されていません")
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

    @MainActor
    private func launchPDFWindow(workspace: URL? = nil) -> XCUIElement {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "pdf"
        app.launchEnvironment["WHUB_PDF_TEST_WORKSPACE"] = workspace?.path
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }
        return app.windows["PDF UI Test"]
    }
}

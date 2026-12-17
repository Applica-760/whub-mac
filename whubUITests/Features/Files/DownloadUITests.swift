import XCTest

// DL-F-026：ExplorerでDownloadを選ぶと、保存ダイアログを表示せずに取得が始まる。
// DL-F-027：起動直後から転送中も全件完了後も、上部ツールバーにダウンロードボタンが表示される。
// - 起動直後はtestOpensDownloadsFromToolbarWithEmptyHistory、転送中はtestStopsActiveDownloadFromToolbarListで検証。
// 未検証：全件完了後のボタン表示。
// DL-F-031：完了した行をクリックすると、そのDownloadの保存先がFinderで開く。
// - 完了行の操作可否はDownloadToolbarViewTestsで検証。
// DL-F-032：取得や保存に失敗した項目と理由を確認できる。
// - 失敗データの保持はDownloadToolbarViewTestsで検証。
// DL-F-033：失敗した履歴には再試行の操作を表示しない。
// DL-F-035：アプリを再起動すると前回の履歴は表示されず、保存済みのファイルは残る。
// 未作成（UI結合）：DL-F-026、DL-F-031〜DL-F-033、DL-F-035
final class DownloadUITests: XCTestCase {
    // DL-F-028：ボタンをクリックすると一覧が開き、Downloadの実行ごとにProject名と実行時刻を1行に表示する。
    // - 履歴行の表示データ生成はDownloadToolbarViewTestsで検証。
    // 未検証：実転送時のポップオーバー表示。
    @MainActor
    func testOpensDownloadsFromToolbarWithEmptyHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "download"
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }

        let toolbar = app.windows["Download UI Test"].toolbars.firstMatch
        guard toolbar.waitForExistence(timeout: 5) else {
            XCTFail("テスト用ウインドウのツールバーが表示されません")
            return
        }
        let button = toolbar.buttons["downloads.toolbar"]
        let title = app.popovers.staticTexts["Downloads"]

        // DL-F-027 基準：履歴が空の起動直後でも、ツールバーのボタンをクリックできる。
        guard button.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("起動直後にツールバーのダウンロードボタンを操作できません")
            return
        }

        // DL-F-028 基準：クリックすると、閉じていたダウンロード一覧がポップオーバーで開く。
        XCTAssertFalse(title.exists)
        button.click()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
    }

    // DL-F-029：一覧の各行で進捗率、完了数、総数、失敗件数を確認できる。
    // - 失敗件数の表示データ生成はDownloadToolbarViewTestsで検証。
    // DL-F-030：Workspaceの切り替え後も、一覧から実行中のDownloadの進捗を確認し、その行の操作を一括停止できる。
    // - 前提：3件のうち1件目を保存済み、2件目を転送中、3件目を開始待ちにする。
    // 未検証：Workspaceを切り替えた後の一覧の操作（テスト用ウインドウにWorkspaceがないため）。
    @MainActor
    func testStopsActiveDownloadFromToolbarList() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "download"
        app.launchEnvironment["WHUB_UI_TEST_ACTIVE_DOWNLOAD"] = "1"
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }

        let toolbar = app.windows["Download UI Test"].toolbars.firstMatch
        guard toolbar.waitForExistence(timeout: 5) else {
            XCTFail("テスト用ウインドウのツールバーが表示されません")
            return
        }
        let button = toolbar.buttons["downloads.toolbar"]

        // DL-F-027 基準：転送中も、ツールバーのボタンをクリックできる。
        guard button.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("転送中にツールバーのダウンロードボタンを操作できません")
            return
        }
        button.click()

        // DL-F-029 基準：一覧の行に、3件中1件の保存を反映した進捗率と完了数・総数が出る。
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.staticTexts["33%"].waitForExistence(timeout: 5))
        XCTAssertTrue(popover.staticTexts["1 / 3 ファイル"].exists)

        // DL-F-030 基準：行の停止ボタンを押すと、その実行が停止済みになり、停止ボタンが消える。
        let stop = popover.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.row.cancel."))
            .firstMatch
        XCTAssertTrue(stop.exists)
        stop.click()
        XCTAssertTrue(popover.staticTexts["停止済み"].waitForExistence(timeout: 5))
        XCTAssertFalse(stop.exists)
    }

    // DL-F-034：転送中にアプリを終了しようとすると、終了確認にダウンロード中である旨が表示される。
    @MainActor
    func testWarnsAboutActiveDownloadWhenQuitting() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["WHUB_UI_TEST"] = "download"
        app.launchEnvironment["WHUB_UI_TEST_ACTIVE_DOWNLOAD"] = "1"
        app.launch()
        addTeardownBlock { () async throws in await app.terminate() }

        let toolbar = app.windows["Download UI Test"].toolbars.firstMatch
        guard toolbar.waitForExistence(timeout: 5) else {
            XCTFail("テスト用ウインドウのツールバーが表示されません")
            return
        }
        let button = toolbar.buttons["downloads.toolbar"]
        guard button.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("ツールバーのダウンロードボタンを操作できません")
            return
        }
        button.click()
        guard app.popovers.staticTexts["33%"].waitForExistence(timeout: 5) else {
            XCTFail("転送中のダウンロードが一覧に表示されません")
            return
        }

        // DL-F-034 基準：転送中に⌘Qを押すと、終了確認にダウンロード中のファイルがあることが表示される。
        app.typeKey("q", modifierFlags: .command)
        let warning = app.staticTexts
            .containing(NSPredicate(format: "value CONTAINS %@", "ダウンロード中のファイルがあり"))
            .firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))

        // DL-F-034 基準：終了確認でキャンセルを選ぶと、アプリは終了しない。
        app.buttons["キャンセル"].click()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }
}

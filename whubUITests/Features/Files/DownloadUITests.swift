import XCTest

// DL-F-026：ExplorerでDownloadを選ぶと、保存ダイアログを表示せずに取得が始まる。
// DL-F-029：一覧の各行で進捗率、完了数、総数、失敗件数を確認できる。
// - 表示データの生成はDownloadToolbarViewTestsで検証。実画面の描画は未検証。
// DL-F-030：Workspaceの切り替え後も、一覧から実行中のDownloadの進捗を確認し、その行の操作を一括停止できる。
// - 停止可否の判定はDownloadToolbarViewTestsで検証。実操作と停止は未検証。
// DL-F-031：完了した行をクリックすると、そのDownloadの保存先がFinderで開く。
// - 完了行の操作可否はDownloadToolbarViewTestsで検証。実クリックとFinder起動は未検証。
// DL-F-032：取得や保存に失敗した項目と理由を確認できる。
// - 失敗データの保持はDownloadToolbarViewTestsで検証。実画面の描画は未検証。
// DL-F-033：失敗した履歴には再試行の操作を表示しない。
// DL-F-034：転送中にアプリを終了しようとすると、終了確認にダウンロード中である旨が表示される。
// DL-F-035：アプリを再起動すると前回の履歴は表示されず、保存済みのファイルは残る。
// 未作成（UI結合）：DL-F-026、DL-F-029〜DL-F-035
final class DownloadUITests: XCTestCase {
    // DL-F-027：起動直後から転送中も全件完了後も、上部ツールバーにダウンロードボタンが表示される。
    // DL-F-028：ボタンをクリックすると一覧が開き、Downloadの実行ごとにProject名と実行時刻を1行に表示する。
    // - 履歴行の表示データ生成はDownloadToolbarViewTestsで検証。
    // 未検証：転送中・全件完了後のボタン表示と、実転送時のポップオーバー表示。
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
}

# whubUITests

アプリを起動し、ボタンの有無・メニュー操作・実ウインドウ上の振る舞いを検証する UI テストターゲット。共通規約（要求ID・検証範囲・基本原則・記録方針）は[テストの書き方](../docs/operations/testing.md)を参照する。

## 役割と境界

- 実際のアプリ上で操作できること自体を検証する。表示属性や内部状態の検証は[whubTests](../whubTests/README.md)に任せる。
- 結合テストは代表的な操作に限る。
- 階層は `whub/` の実装に合わせ、`Components/` と `Features/<Feature>/` の配下に置く。

## テスト用アプリの起動とターゲット共有

- テスト専用ウインドウが必要な UI テストは、`XCUIApplication` に `launchEnvironment["WHUB_UI_TEST"]` と `launchArguments = ["-ApplePersistenceIgnoreState", "YES"]` を渡して起動し、`addTeardownBlock` で `app.terminate()` を呼ぶ。
- 起動時の分岐は [WhubDebugLauncher.swift](WhubDebugLauncher.swift) に集約する。
- `WhubDebugLauncher.swift` と各 `*UITestApp.swift` は、`whub.xcodeproj/project.pbxproj` の `membershipExceptions` で `whub` ターゲットに含め、`whubUITests` ターゲットからは除外して共有している。新しい `*UITestApp.swift` を追加するときは、`project.pbxproj` の両ターゲットの例外へ登録する。

## 補助コードの配置

- 1テストファイル専用の補助処理は、そのファイル内で `private` にする。
- 特定の Feature／Component の UI テスト群で共有する基底クラスやハーネスは、対象配下に置く（例：[PDFUITestCase.swift](Features/Files/PDF/PDFUITestCase.swift)）。
- 複数 UI テストを横断するアプリ起動切替は直下の [WhubDebugLauncher.swift](WhubDebugLauncher.swift) に置く。

## 実行

UI テストは実際の画面・ウインドウを操作するため、実行前に利用者へ確認する。プロジェクトルートで `-only-testing:whubUITests/<クラス名>` を指定して実行する。

```sh
xcodebuild test \
  -project whub.xcodeproj \
  -scheme 'whub (whub project)' \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  -disableAutomaticPackageResolution \
  -skipPackageUpdates \
  -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance 120 \
  -only-testing:whubUITests/MarkdownUITests
```

# whubTests

GUI の表示属性・内部状態・Store／View／Component のテストを置くターゲット。共通規約（要求ID・検証範囲・基本原則・記録方針）は[テストの書き方](../docs/operations/testing.md)を参照する。

## 配置

- 階層は `whub/` の実装に合わせ、`Components/` と `Features/<Feature>/` の配下に置く。
- アプリを起動して画面操作そのものを検証するテストは[whubUITests](../whubUITests/README.md)に分ける。
- テストホストは [WhubDebugLauncher.swift](../whubUITests/WhubDebugLauncher.swift) の `UnitTestHostApp` を使い、メインウインドウや本番の `workspace.store` を開かずに実行する。

## 補助コード（Helpers）の配置

| スコープ | 配置先 | ルール |
| --- | --- | --- |
| 1テストファイル専用 | 対象テストファイル内 | `private` に閉じ込める |
| 単一 Feature 内でのみ共有 | `Features/<Feature>/Helpers/` | 対象 Feature 外から参照しない（例：`Files/Helpers/GitTestFixture.swift`・`Files/Helpers/PDFTestFixture.swift`・`AgentBook/Helpers/AgentBookTestHelpers.swift`・`AgentUsage/Helpers/UsageCLIFixture.swift`） |
| 複数 Feature や `Components` を横断 | [Helpers/](Helpers/) | 役割ベースで配置する（非同期待機・AppKit操作・インメモリ `ModelContainer`・横断利用する Agent スタブ等） |

### `whubTests/Helpers/` の構成

| ファイル | 役割 |
| --- | --- |
| `AsyncTestHelpers.swift` | 期限付きの非同期待機（`waitUntil`・`testEventually`） |
| `AppKitTestHelpers.swift` | `TestKeyWindow`・キー送信（`sendCommandKey`）・NSView 探索（`findViews`）・テスト画像生成（`testImage`） |
| `ModelContainerTestHelpers.swift` | インメモリ `ModelContainer` 生成（`testModelContainer`） |
| `AgentTestHelpers.swift` | 複数 Feature 横断で使う Agent スタブ（`TestAgentSession`・`testAgentTarget`・`testHistoryEntry`） |
| `RemoteAgentTestHelpers.swift` | Remote Agent テスト用サーバーとフィクスチャ（`RemoteAgentFixture`・`RemoteAgentTestServer`） |

## 実行

プロジェクトルートで実行する。対象は `-only-testing:whubTests/<Suite名>` で絞る。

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
  -only-testing:whubTests/MarkdownViewTests \
  -only-testing:whubTests/MarkdownCodeBlockTests
```

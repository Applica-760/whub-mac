# ドキュメント一覧

## 設計・操作・運用

| 文書 | 内容 |
| --- | --- |
| [MacとLinuxの責務](architecture/remote-development.md) | 責務分担・通信経路・Agentの寿命・dev／prod |
| [HTTP API](reference/api/README.md) | Files・Agent・Managerのエンドポイント |
| [キーボードショートカット](reference/shortcuts.md) | キー操作 |
| [Swift / SwiftUIの実装メモ](reference/swift-and-swiftui-concepts.md) | 言語・UIの実装で使う概念 |
| [テストの書き方](operations/testing.md) | 要求の配置・基本原則・検証の記録（ターゲット別規約への導線） |
| [SwiftLint](operations/swiftlint.md) | 検査の実行・ルール追加・Baselineの管理 |
| [ビルド・起動・Archive](operations/build.md) | GUI・CLIのビルドと起動手順 |
| [Serverの設定・更新・復旧](operations/server-releases.md) | Serverのリリース運用 |

## Package・Feature

| README | 内容 |
| --- | --- |
| [WhubPackage](../Packages/WhubPackage/README.md) | ターゲットの構成・責務・依存関係 |
| [Agent](../whub/Features/Agent/README.md) | 会話・接続・実行状態の管理 |
| [AgentBook](../whub/Features/AgentBook/README.md) | タブ・会話表示・入力操作 |
| [Files](../whub/Features/Files/README.md) | ファイル一覧・編集・Git差分 |

# ドキュメント一覧

## 設計・操作・運用

| 文書 | 内容 |
| --- | --- |
| [MacとLinuxの責務](architecture/remote-development.md) | 責務分担・通信経路・Agentの寿命・dev／prod |
| [HTTP API](reference/api/README.md) | Files・Agent・Managerのエンドポイント |
| [キーボードショートカット](reference/shortcuts.md) | キー操作 |
| [Swift / SwiftUIの実装メモ](reference/swift-and-swiftui-concepts.md) | 言語・UIの実装で使う概念 |
| [テストコード作成規約](reference/testing.md) | テストの配置・冒頭コメント・命名・検証と補助コード |
| [要求仕様の書き方](reference/requirements.md) | 要求ID・前提／操作／期待結果・テストとの対応 |
| [ビルド・起動・Archive](operations/build.md) | GUI・CLIのビルドと起動手順 |
| [Serverの設定・更新・復旧](operations/server-releases.md) | Serverのリリース運用 |

## 要求仕様

| 文書 | 内容 |
| --- | --- |
| [タブ](specifications/common/tabs.md) | ショートカット・フォーカス・状態保持・最後のタブを閉じる動作 |
| [Markdown](specifications/common/markdown.md) | インラインコード・数式の描画、プレビュー、コピーボタン |
| [Claude Code](specifications/WhubAgent/claude-code.md) | 受信・履歴の一覧と再開・要求への回答・モデルと状態表示 |

## Package・Feature

| README | 内容 |
| --- | --- |
| [WhubPackage](../Packages/WhubPackage/README.md) | ターゲットの構成・責務・依存関係 |
| [Agent](../whub/Features/Agent/README.md) | 会話・接続・実行状態の管理 |
| [AgentBook](../whub/Features/AgentBook/README.md) | タブ・会話表示・入力操作 |
| [Files](../whub/Features/Files/README.md) | ファイル一覧・編集・Git差分 |

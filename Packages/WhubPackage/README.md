# WhubPackage

保存モデル、Agent実行、HTTP通信、CLI／ServerをまとめたSwift Package。GUIの画面・タブ・編集状態はPackage外の `whub/Features/` が担当する。

## 構成と依存関係

| ターゲット | 責務 | 依存先 |
| --- | --- | --- |
| WhubCore | GUI／CLIの保存モデル、SSHの共通処理 | なし |
| WhubGit | Git状態・ファイル差分・行差分の取得と差分ツリーの構築。Foundationのみを利用 | なし |
| WhubAgent | Local／Remote共通のAgent実行・会話状態・モデル、Codex・Claude Code・Antigravityとの接続 | なし |
| WhubClient | Files／Git／Agent／ManagerのHTTP通信とRemote Agentの状態同期 | WhubAgent |
| WhubCLI | `whub projects` でProject名の一覧をJSON出力。`whub host <Host.name>` で登録HostへSSH接続 | WhubCore |
| WhubServer | Files／Git／Agent／Manager APIとServer更新。実行ファイルは`whub-server` | WhubAgent、WhubGit、Hummingbird |

GUIはWhubCore・WhubGit・WhubAgent・WhubClientを利用する。WhubClientからWhubServerへの接続はHTTP通信であり、ターゲット間の依存ではない。

## ディレクトリ

| 配置 | 内容 |
| --- | --- |
| `Package.swift` | 製品・ターゲット・依存関係の定義 |
| `Sources/<ターゲット名>/` | 各ターゲットの実装 |
| `Tests/WhubAgentTests/` | Antigravity・Claude Code・Codexアダプターの単体テスト |
| `Tests/WhubCoreTests/` | SSH接続状態のテスト |
| `Tests/WhubGitTests/` | Gitファイル差分・差分ツリーのテスト |
| `Tests/WhubServerTests/` | Files／Git／Agent／Manager API、ビルド・リリース処理のテスト |

## 関連文書

- [テストの書き方](../../whubTests/README.md)
- [MacとLinuxの責務](../../docs/architecture/remote-development.md)
- [HTTP API](../../docs/reference/api/README.md)
- [ビルド・起動・Archive](../../docs/operations/build.md)
- [Serverの設定・更新・復旧](../../docs/operations/server-releases.md)

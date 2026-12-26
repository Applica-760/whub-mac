# WhubPackage

保存モデル、Agent実行、HTTP通信、CLI／ServerをまとめたSwift Package。GUIの画面・タブ・編集状態はPackage外の `whub/Features/` が担当する。

## 構成と依存関係

| ターゲット | 責務 | 依存先 |
| --- | --- | --- |
| WhubCore | GUI／CLIの保存モデル、SSHの共通処理 | なし |
| WhubGit | Git状態・ファイル差分・行差分の取得と差分ツリーの構築。Foundationのみを利用 | なし |
| WhubAgent | Local／Remote共通のAgent実行・会話状態・モデル、Codex・Claude Code・Antigravityとの接続 | なし |
| WhubClient | Files／Git／Agent／ManagerのHTTP通信とRemote Agentの状態同期 | WhubAgent |
| WhubCLI | `whub` CLI（Project 一覧、Host SSH 接続、worktree 作成・削除、PR 作成・マージ） | WhubCore |
| WhubServer | Files／Git／Agent／Manager APIとServer更新。実行ファイルは`whub-server` | WhubAgent、WhubGit、Hummingbird |

GUIはWhubCore・WhubGit・WhubAgent・WhubClientを利用する。WhubClientからWhubServerへの接続はHTTP通信であり、ターゲット間の依存ではない。

## ディレクトリ

| 配置 | 内容 |
| --- | --- |
| `Package.swift` | 製品・ターゲット・依存関係の定義 |
| `Sources/<ターゲット名>/` | 各ターゲットの実装 |
| `Tests/WhubAgentTests/` | Antigravity・Claude Code・Codexアダプターの単体テスト |
| `Tests/WhubCLI/` | `whub` CLI（worktree・PR 操作、結合テスト）のテスト |
| `Tests/WhubCoreTests/` | SSH接続状態のテスト |
| `Tests/WhubGitTests/` | Gitファイル差分・差分ツリーのテスト |
| `Tests/WhubServerTests/` | Files／Git／Agent／Manager API、ビルド・リリース処理のテスト |

## WhubCLI

| コマンド | 概要 |
| --- | --- |
| `whub projects` | 登録済み Project 名の一覧を JSON 出力する |
| `whub host <Host.name>` | 登録済み Host へ SSH 接続する |
| `whub wt create <Project.name> <Issue.number>` | `main` から `issue/ISSUE` の worktree を作成し、Issue 紐づけと初回 push を行う |
| `whub wt rm <Project.name> <Issue.number>` | マージ完了後の worktree とローカル・リモートの `issue/ISSUE` ブランチを削除する |
| `whub pr create <Project.name> <Issue.number>` | `issue/ISSUE` を push し、`Closes #ISSUE` 付きの `main` 向け PR を作成する |
| `whub pr merge <Project.name> <Issue.number>` | 条件を満たす PR をマージし、Issue クローズ確認後に親 `main` を同期する |

### `whub wt rm` の動作と対象

- 呼び出し：`whub wt rm <Project.name> <Issue.number>`（オプションなし）
- 終了コード：成功時は標準出力なしで `0`、処理失敗時は理由を標準エラーに出して `1`、引数過不足時は usage を標準エラーに出して `2`
- 事前確認：対象 Issue が対象リポジトリの `issue/ISSUE` から `main` への `MERGED` PR で閉じていること、親リポジトリの worktree 登録が対象パスと `issue/ISSUE` に一致すること、`git fetch origin` 後に `main` と `origin/main` が一致すること、worktree に未コミット変更・未追跡ファイルがないこと、`issue/ISSUE` が `main` に取り込まれていること
- 削除する対象：事前確認をすべて通過した対象 worktree（`git worktree remove`、`--force` なし）、ローカルの `issue/ISSUE` ブランチ（`git branch -d`、`-D` なし）、および `origin` に残っている場合の `issue/ISSUE` リモートブランチ（`git push origin --delete`）
- 保持する対象：親リポジトリの `main` とマージ履歴、他の worktree・ブランチ、および事前確認に失敗した場合の対象 worktree・両ブランチ

## 関連文書

- [テストの書き方](../../docs/operations/testing.md)
- [WhubPackageのテスト規約](Tests/README.md)
- [MacとLinuxの責務](../../docs/architecture/remote-development.md)
- [HTTP API](../../docs/reference/api/README.md)
- [ビルド・起動・Archive](../../docs/operations/build.md)
- [Serverの設定・更新・復旧](../../docs/operations/server-releases.md)

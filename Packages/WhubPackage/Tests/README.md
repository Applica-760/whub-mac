# WhubPackage Tests

[WhubPackage](../README.md) に含まれる各ターゲットの単体・結合テスト。共通規約（要求ID・検証範囲・基本原則・記録方針）は[テストの書き方](../../../docs/operations/testing.md)を参照する。

## ターゲット構成と OS 前提

[Package.swift](../Package.swift) の `#if os(Linux)` 分岐に従い、ターゲットごとに実行対象 OS が分かれる。

| ディレクトリ | テストターゲット | 対象 OS | 主な検証対象 |
| --- | --- | --- | --- |
| `WhubAgentTests/` | `WhubAgentTests` | macOS / Linux | 各 Agent アダプター・Runtime の単体テスト |
| `WhubGitTests/` | `WhubGitTests` | macOS / Linux | Git ファイル差分・行差分・差分ツリー |
| `WhubServerTests/` | `WhubServerTests` | macOS / Linux | Files／Git／Agent／Manager API・監視・ビルド処理 |
| `WhubCLI/` | `WhubCLITests` | macOS のみ | `whub` CLI の worktree・PR 操作と結合テスト |
| `WhubCoreTests/` | `WhubCoreTests` | macOS のみ | 保存モデル・SSH 接続状態 |

## 補助コードの配置

- 1テストファイル専用なら、そのファイル内で `private` にする。
- ターゲット内の特定サブ領域だけで共有する補助コードは、同じディレクトリに置く（例：`WhubAgentTests/Runtime/RuntimeTestHelpers.swift`・`WhubAgentTests/Adapter/Copilot/CopilotTestACP.swift`・`WhubCLI/Worktree/WorktreeRemoveTestHelpers.swift`）。
- ターゲット内の複数ディレクトリを横断する補助コードは `Tests/<ターゲットディレクトリ>/Helpers/` に置く（例：`WhubCLI/Helpers/GHTestHelpers.swift`・`WhubCLI/Helpers/ProjectRepositoryFixture.swift`）。
- CLI や外部プロセスを使う結合テストは、テストごとに一時ディレクトリとスタブスクリプトを用意し、`defer` や `deinit` で削除する。実リポジトリや稼働中サービスに依存させない。

## 実行

プロジェクトルートで実行する。特定の Suite やテストに絞る場合は `--filter` を使う。

```sh
swift test \
  --package-path Packages/WhubPackage \
  --only-use-versions-from-resolved-file
```

```sh
swift test \
  --package-path Packages/WhubPackage \
  --only-use-versions-from-resolved-file \
  --filter FileDiffTests
```

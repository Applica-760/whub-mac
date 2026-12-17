# テストの書き方

GUIとSwift Packageのテストに共通する規約。対象と期待結果は[プロジェクトの規約](../AGENTS.md)に従って合意する。

## 要求と検証範囲

- 利用者から見える挙動を、一つの要求につき一つ書く。コメントには関数名とコードから読み取れない意図だけを残す。
- 要求は `// ID：期待結果` の1行で書く。結果を左右する前提・操作や、実装上の制約がある場合だけ `// - 前提：…` のように続ける。
- 要求IDは `TAB-F-001` のように、機能名・分類・連番で付ける。分類はF（機能要件）、N（非機能要件）、D（設計上の保証）。改名や並べ替えでもIDを維持し、廃止したIDは再利用しない。
- 一つのテストに対応する要求は `@Test` の直前に書く。複数にまたがる要求は関連する `@Suite` の直前に一度だけ書き、対応するテストを示す。
- 要求の持ち主がコードを読まずに判定できるよう、合格基準は該当する検査の直前に `// ID 基準：…` と日本語で書く。
- 一部だけ検証する場合は、未検証の部分を `// 未検証：…` で書く。自動テストが未作成の要求は関連する `@Suite` の直前に置き、`// 未作成：…` と書く。
- 関数だけを先に仮置きする場合は、要求を `@Test(.disabled("未作成"))` の直前に移す。関数内には検査する内容をコメントで書き、検査を実装したら無効化を解除する。

## テストの配置

- 階層は実装に合わせる。テストはwhubTests/に置き、アプリを起動して操作するUIテストだけをwhubUITests/に分ける。Swift Packageのテストは [Packages/WhubPackage/Tests/](../Packages/WhubPackage/Tests/) のターゲット別ディレクトリに置く。
- 表示の属性や内部の状態はwhubTestsで確かめる。ボタンの有無やメニューからの操作など、実際のアプリで操作できること自体はUIテストで確かめる。
- 結合テストは代表的な操作に限る。共有する補助コードは [whubTests/Helpers/](Helpers/) に置き、一つのファイル専用ならその中で `private` にする。

## テストの書き方

- ファイル名とSuite名（UIテストはクラス名）を `<対象名>Tests` に揃える。
- エラーの検証では型と必要な値を確かめる。
- テストごとにデータや接続を用意し、`defer` などで後片付けする。実行順や稼働中のサービスに依存させず、並列実行を前提にする。`@MainActor` はテスト全体の排他を保証せず、`.serialized` も別Suiteとの競合を防がない。
- 非同期処理は応答や状態を期限付きで待ち、期限を超えたら失敗させる。起動したTaskも終了させる。

## 実行

プロジェクトルートで実行する。対象は `-only-testing:<ターゲット>/<Suite名>` で絞る。UIテストは画面を操作するため、実行前に利用者へ確認する。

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

## 検証と記録

変更した挙動と影響を受ける呼び出し側を確認する。実行コマンド・対象コミット・成否・未確認範囲をIssueへ記録する。ビルド・テスト・画面確認の結果は個別に記す。

要求や期待値を変えるときは、理由と合意をIssueに残し、テストと要求コメントを見直す。別の振る舞いに置き換える場合は新しいIDを付ける。未決事項はIssueに残し、廃止した要求の履歴はGitで追う。

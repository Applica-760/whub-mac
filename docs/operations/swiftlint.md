# SwiftLint

Baselineの相対パスが一致するよう、[.swiftlint.yml](../../.swiftlint.yml) があるルートで `swiftlint lint --no-cache` を実行する。

## ルールの追加

- 組み込みルールは `only_rules` にIDを追加する。重大度や閾値は同名のキーで指定する。
- 独自ルールは `custom_rules` の `no_preview` を参考に、正規表現・対象構文・メッセージ・重大度を指定する。

## Baselineの更新

[.swiftlint-baseline.json](../../.swiftlint-baseline.json) から修正済みのエラーだけを削除する。
新たな違反まで除外しないよう、全件を再登録しない。

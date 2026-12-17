import Testing

@Suite @MainActor
struct CopilotAdditionalInputTests {
    // CP-F-012：回答開始前・生成中・ツール実行中に文章を追送しても、元の処理を止めずに同じ依頼に一度だけ加わる。
    @Test(.disabled("未作成"))
    func steersTextWithoutReplacingRunningTurn() async throws {
        // 応答を保留したまま各段階で追送し、同じセッションへのsteeringが1回だけ届くことを確認する。
        // 元のpromptが取り消されず、追送用の別のpromptも始まらないことを確認する。
    }

    // CP-F-013：実行中に画像を追送すると、元の入力を残したまま同じ依頼で追加の画像を参照できる。
    @Test(.disabled("未作成"))
    func steersAttachedImageInRunningTurn() async throws {
        // 元のpromptには手を加えず、同じセッションへのsteeringに画像データとメディア種別が含まれることを確認する。
    }

    // CP-F-015：実行前・中断要求中・完了後の追送は拒否され、意図しない新しい依頼が始まらない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsAdditionalInputWithoutSending() async throws {
        // 追送を拒否した状態ごとに、steeringも新規promptも送信されないことを確認する。
    }
}

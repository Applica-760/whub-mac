import Testing

@Suite @MainActor
struct CopilotStatusTests {
    // CP-F-035：現在の会話の総容量から使用量を引いたコンテキスト残量を確認でき、未取得と残量ゼロを区別できる。
    @Test(.disabled("未作成"))
    func reportsLatestSessionUsageAsStatusContent() async throws {
        // 現在のセッションの最新usage_updateから残量を表示し、通知がない場合と使い切った場合を区別することを確認する。
    }
}

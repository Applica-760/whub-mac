import Testing

@Suite @MainActor
struct CopilotAgentBookTests {
    // CP-F-001：AgentBookでCopilotを選ぶと、Copilotと識別できるタブで選択した作業ディレクトリの会話を開始できる。
    @Test(.disabled("未作成"))
    func selectsCopilotAndStartsLocalConversationInAgentBook() async throws {
        // AgentBookからCopilotを選び、選択したディレクトリで会話を開始して、応答がそのタブに表示されることを確認する。
    }

    // CP-F-003：回答後に続けて質問すると、以前のやり取りを残して同じ会話の次のページに質問と回答が追加される。
    @Test(.disabled("未作成"))
    func appendsFollowUpExchangeToNextPage() async throws {
        // 既存の偽セッションで2往復し、1ページ目を残したまま同じタブの次のページに2往復目が載ることを確認する。
    }

    // CP-F-004：別のタブに移っても元のタブで処理が続き、戻るとその会話の最新状態が表示される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func keepsConversationRunningAcrossTabSwitches() async throws {
        // 実行中に別タブへ移ってから元の会話に更新を届け、戻ったとき同じ会話にその更新が表示されることを確認する。
    }

    // CP-F-014：続けて複数回追送しても、最初の依頼と追送が送信順に同じページに残り、途中で完了扱いにならない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func keepsAdditionalInputsOnRunningExchangePage() async throws {
        // 追送の順序とページの所属を確認し、追送の受付だけでは実行中の表示が終わらないことを確認する。
    }

    // CP-F-022：前面の応答が止まっただけでは通知せず、依頼に紐づくバックグラウンド処理も含めて正常に完了した時点で1回だけ通知する。
    @Test(.disabled("未作成"))
    func notifiesOnceWhenBackgroundWorkCompletes() async throws {
        // Copilotアダプタに前面停止と実際の完了を別々に通知し、タブの完了通知が後者でだけ1回届くことを確認する。
    }

    // CP-F-023：依頼が失敗すると理由が分かり、正常完了の通知は出ない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func showsFailureWithoutSendingCompletionNotification() async throws {
        // 既存の偽セッションで依頼を失敗させ、失敗理由が分かり、完了バッジと完了通知が出ないことを確認する。
    }
}

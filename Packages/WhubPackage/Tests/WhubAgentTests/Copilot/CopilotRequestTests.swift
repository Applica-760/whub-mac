import Testing

@Suite @MainActor
struct CopilotRequestTests {
    // CP-F-024：承認を求められた操作の対象と内容を実行前に確認でき、AgentBookがCLIの設定を上書きして自動承認しない。
    @Test(.disabled("未作成"))
    func emitsApprovalRequestWithCommandBeforeExecution() async throws {
        // 実行予定のコマンドを含む承認要求が届き、利用者の操作までは承認応答を送らないことを確認する。
    }

    // CP-F-025：Copilotが提示した許可範囲を区別して選べ、選んだ範囲だけが適用される。
    @Test(.disabled("未作成"))
    func sendsAllowOptionAndAcceptsPendingCommandRequest() async throws {
        // 許可範囲ごとに、選んだオプションIDだけを元の要求に返し、その要求が許可済みになることを確認する。
    }

    // CP-F-026：操作を拒否すると対象の要求に拒否が伝わり、その操作は実行されない。
    @Test(.disabled("未作成"))
    func sendsRejectOptionAndDeclinesPendingCommandRequest() async throws {
        // 元の要求に拒否オプションだけを返し、その要求が拒否済みになることを確認する。
    }

    // CP-F-027：単一選択・複数選択・自由記述の質問が同時に届いても、各回答が対応する質問に渡る。
    @Test(.disabled("未作成"))
    func answersSingleMultiAndFreeTextElicitationQuestions() async throws {
        // 1つのフォームに異なる種類の設問を入れ、各回答が設問IDと対応して元の要求に返ることを確認する。
    }

    // CP-F-028：質問への回答の辞退とキャンセルが別の意思として伝わり、空の回答として送られない。
    @Test(.disabled("未作成"))
    func distinguishesDeclinedAndCancelledElicitationResponses() async throws {
        // 辞退とキャンセルで異なるアクションを返し、どちらも空の回答として承諾しないことを確認する。
    }

    // CP-F-029：必須の回答が欠けている場合や選択が無効な場合は送信せず、回答を修正できる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsIncompleteOrMismatchedElicitationResponse() async throws {
        // 不正な回答を送信せずに理由を返し、同じ要求が修正後の回答を受け付けることを確認する。
    }

    // CP-F-030：回答済み・終了済みの要求に再度応答しても、二重送信されず、別の要求の回答にもならない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsResponsesToResolvedRequests() async throws {
        // 解決済みのIDでの再操作を拒否し、送信回数も別の保留中の要求も変わらないことを確認する。
    }
}

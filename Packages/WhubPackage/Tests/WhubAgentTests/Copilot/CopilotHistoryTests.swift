import Testing

@Suite @MainActor
struct CopilotHistoryTests {
    // CP-F-036：同じ作業ディレクトリのCopilotの会話を、ターミナルで始めたものも含めて履歴から選べる。
    @Test(.disabled("未作成"))
    func loadsHistoryEntriesFromSessionList() async throws {
        // session/listに対象ディレクトリを渡し、ターミナルで始めた会話も選択可能な履歴に含まれることを確認する。
    }

    // CP-F-037：履歴が複数ページに分かれていても、同じ会話が重複せずに古い会話までたどれる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func loadsAdditionalHistoryPagesWithoutDuplicateEntries() async throws {
        // 取得したカーソルで続きを取得し、ページ境界に同じ会話が含まれても一覧には一度だけ出ることを確認する。
    }

    // CP-F-038：過去の会話を開くと依頼と回答が元の順序で表示され、開いただけでは新しい回答の生成が始まらない。
    @Test(.disabled("未作成"))
    func restoresExchangesOnResume() async throws {
        // session/loadで指定の会話を読み、入力と回答が元の順に復元され、promptを送信しないことを確認する。
    }

    // CP-F-039：会話を開き直すと過去に指定したスキルが入力として残り、再実行されない。
    @Test(.disabled("未作成"))
    func restoresSkillInputsWithoutExecutingThem() async throws {
        // 復元時にスキルが元の依頼の入力として残り、CLIに再実行の依頼を送らないことを確認する。復元元は未確認。
    }

    // CP-F-040：復元したツールの操作と結果が対応し、回答本文のないツールだけのやり取りも残る。
    @Test(.disabled("未作成"))
    func restoresToolCallsAndSplitsToolOnlyTurnsOnResume() async throws {
        // 復元したツールのIDと成否・結果を照合し、回答のないやり取りが次のやり取りと混ざらないことを確認する。
    }

    // CP-F-041：会話を開き直しても追送は元の依頼に対応し、進捗メッセージは最終回答と区別される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func restoresAdditionalInputsAndProgressOnOriginalExchange() async throws {
        // 追送が別の依頼に分かれず、途中の応答と確定済みの回答が元の区分で復元されることを確認する。
    }

    // CP-F-042：復元した会話に続けて送信すると、新しい会話に切り替わらず同じ会話に回答が追加される。
    @Test(.disabled("未作成"))
    func appendsFollowUpAnswerToResumedConversation() async throws {
        // 再開したセッションIDへ次の依頼を送り、復元したやり取りの後に回答が追加されることを確認する。
    }

    // CP-F-043：会話が見つからない場合や復元に失敗した場合は理由が分かり、空の新規会話が再開結果として表示されない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func failsResumeWithoutStartingNewConversation() async throws {
        // 履歴取得時の理由が再開エラーに残り、session/newや空の復元結果で成功扱いにしないことを確認する。
    }
}

import Testing

@Suite @MainActor
struct CopilotAdapterTests {
    // CP-F-002：接続できないとき、CLIが見つからない場合とサインインが必要な場合を区別できる。
    @Test(.disabled("未作成"))
    func distinguishesMissingCLIFromSignInRequired() async throws {
        // 実行ファイルが見つからない場合と、セッション開始時に認証を求められた場合のエラーを比較する。
    }

    // CP-F-005：実行中にCLIとの接続が切れると、失敗したことが分かり、実行中や承認待ちの状態が残らない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func failsRunningTurnAndClearsPendingRequestsOnDisconnect() async throws {
        // 承認待ちで接続が切れたとき、切断理由を伴ってターンが失敗し、未解決の要求が残らないことを確認する。
    }

    // CP-F-006：ローカルの会話を閉じると接続が終了し、遅れて届いた応答が別の会話に混ざらない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func closesConnectionAndIgnoresLateEvents() async throws {
        // 明示的に閉じた会話のイベント購読が終了し、遅延した応答が別の会話に届かないことを確認する。
    }

    // CP-F-007：送信した本文が依頼として記録され、対応する回答を受け取れる。
    @Test(.disabled("未作成"))
    func sendsTextAndReceivesAnswer() async throws {
        // session/promptの本文と、その依頼に対して受け取った回答を照合する。
    }

    // CP-F-008：添付画像が本文と同じ依頼に含まれ、Copilotが参照できる。
    @Test(.disabled("未作成"))
    func sendsAttachedImageInACPPrompt() async throws {
        // 1回のsession/promptに本文と元の画像データ・メディア種別が含まれることを確認する。
    }

    // CP-F-009：その会話で利用できるスキルを一覧から選べる。
    @Test(.disabled("未作成"))
    func listsSkillsAvailableInSession() async throws {
        // 現在の会話で利用できるスキルと、アダプタが返す候補を照合する。
    }

    // CP-F-010：選んだスキルを指定して本文を送信でき、スキル名が二重に付かない。
    @Test(.disabled("未作成"))
    func sendsSelectedSkillOnce() async throws {
        // 本文にスキル名がある場合も、送信内容に指定が一度だけ含まれることを確認する。
    }

    // CP-F-011：利用できないスキルや非対応の画像を指定すると、本文だけを送らずに理由を示す。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func rejectsUnavailableInputWithoutSending() async throws {
        // 入力ごとに拒否理由を確認し、session/promptの送信回数が増えていないことを確かめる。
    }

    // CP-F-016：途中の応答は作業履歴の「進捗メッセージ」にだけ残り、回答本文には一時的にも表示されない。
    @Test(.disabled("未作成"))
    func keepsProgressMessagesOutOfAnswer() async throws {
        // ツール実行前後の途中の応答が進捗として届き、一度も回答として通知されないことを確認する。
    }

    // CP-F-017：最終回答が確定した時点で、途中の応答を含まない回答が1件のMarkdownとして届く。
    @Test(.disabled("未作成"))
    func publishesOnlyFinalMarkdownAnswer() async throws {
        // 確定前に回答を公開せず、確定時に最終回答の断片だけが1件のMarkdownにまとまることを確認する。
    }

    // CP-F-018：作業履歴でツールの実行内容を確認でき、同じ項目に成功・失敗と結果が反映される。
    @Test(.disabled("未作成"))
    func convertsACPToolCallIntoOneCompletedToolUse() async throws {
        // 同じツールIDの表示名を保ち、実行中から成功または失敗に更新して、対応する結果を残すことを確認する。
    }

    // CP-F-019：並列実行したツールの結果が逆順に届いても、それぞれの操作に正しい結果が反映される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func matchesParallelToolResultsByID() async throws {
        // 呼び出し順と結果の到着順を逆にしても、結果が対応するツールIDにだけ反映されることを確認する。
    }

    // CP-F-020：ファイル変更・検索・計画・コンテキスト圧縮の通知を回答本文に混ぜず、作業履歴で区別できる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func distinguishesOperationKindsInWorkHistory() async throws {
        // 操作の種類が作業履歴で判別でき、操作内容が回答として出力されないことを確認する。
    }

    // CP-F-021：依頼を中断すると実行が止まり、受信済みの内容を残して同じ会話で次の依頼を送れる。
    @Test(.disabled("未作成"))
    func interruptsRunningACPTurn() async throws {
        // 対象セッションに中断を送り、受信済みの出力が残ることと、次の依頼が同じセッションに届くことを確認する。
    }
}

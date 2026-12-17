import Testing

// CP-F-005：実行中にCLIとの接続が切れると、失敗したことが分かり、実行中や承認待ちの状態が残らない。
// CP-F-006：ローカルの会話を閉じると接続が終了し、遅れて届いた応答が別の会話に混ざらない。
// CP-F-016：途中の応答は作業履歴の「進捗メッセージ」にだけ残り、回答本文には一時的にも表示されない。
// CP-F-017：最終回答が確定した時点で、途中の応答を含まない回答が1件のMarkdownとして届く。
// CP-F-018：作業履歴でツールの実行内容を確認でき、同じ項目に成功・失敗と結果が反映される。
// CP-F-019：並列実行したツールの結果が逆順に届いても、それぞれの操作に正しい結果が反映される。
// CP-F-020：ファイル変更・検索・計画・コンテキスト圧縮の通知を回答本文に混ぜず、作業履歴で区別できる。
// CP-F-021：依頼を中断すると実行が止まり、受信済みの内容を残して同じ会話で次の依頼を送れる。
// 未作成：切断・作業履歴・中断の自動テスト。CP-F-005、006、019、020は未合意の案。
@Suite @MainActor
struct CopilotAdapterTests {
    // CP-F-002：接続できないとき、CLIが見つからない場合とサインインが必要な場合を区別できる。
    @Test(.disabled("未作成"))
    func distinguishesMissingCLIFromSignInRequired() async throws {
        // 実行ファイルが見つからない場合と、セッション開始時に認証を求められた場合のエラーを比較する。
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
}

import Testing

@Suite @MainActor
struct CopilotModelTests {
    // CP-F-031：モデル一覧で利用できる候補と現在のモデルを確認できる。
    @Test(.disabled("未作成"))
    func loadsModelOptionsAndPublishesCurrentSelection() async throws {
        // 取得したモデル候補と、選択中として通知されたモデルがCLIの応答と一致することを確認する。
    }

    // CP-F-032：モデルを変更すると同じ会話に反映され、変更だけでは新しい依頼が始まらない。
    @Test(.disabled("未作成"))
    func changesModelWithoutStartingInference() async throws {
        // 同じセッションで変更後の選択が通知され、新規セッションの作成もpromptの送信も行われないことを確認する。
    }

    // CP-F-033：選択中のモデルが対応する推論レベルと現在値を確認でき、変更後の値が反映される。
    @Test(.disabled("未作成"))
    func changesReasoningEffortAndPublishesSelection() async throws {
        // モデルに対応する候補と現在値を照合し、別のレベルを選ぶとモデルは変わらず設定値だけが更新されることを確認する。
    }

    // CP-F-034：モデルや推論レベルの変更を拒否されると、失敗が分かり、画面上だけ設定が切り替わることはない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func preservesCurrentSelectionWhenChangeIsRejected() async throws {
        // CLIがモデルまたは推論レベルの変更を拒否した場合、エラーが返り、変更後の値を現在値として通知しないことを確認する。
    }
}

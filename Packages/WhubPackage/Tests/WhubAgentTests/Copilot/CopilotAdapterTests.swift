import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotAdapterTests {
    // CP-F-002：接続できないとき、CLIが見つからない場合とサインインが必要な場合を区別できる。
    @Test(.timeLimit(.minutes(1)))
    func distinguishesMissingCLIFromSignInRequired() async throws {
        let directory = FileManager.default.currentDirectoryPath
        let missingCLI = CopilotTestACP()
        let unavailable = missingCLI.makeAdapter(startError: AgentError(.adapterFailed, "Copilot CLIが見つかりません。")) { method, _ in
            throw AgentError(.unsupported, "想定外のACP要求: \(method)")
        }
        defer { unavailable.close() }

        // CP-F-002 基準：CLIがなければ接続時にその理由が分かり、ACP通信は始まらない。
        await #expect { try await unavailable.connect(directory: directory) } throws: {
            guard let error = $0 as? AgentError else { return false }
            return error.message.contains("CLIが見つかりません")
        }
        #expect(missingCLI.requests.isEmpty)

        let signedOut = CopilotTestACP()
        let needsSignIn = signedOut.makeAdapter { method, _ in
            switch method {
            case "initialize":
                .result(["protocolVersion": 1, "authMethods": [[
                    "id": "copilot-login", "name": "Log in with Copilot CLI", "description": "Run `copilot login` in the terminal",
                ]]])
            case "session/new":
                .error(code: -32000, message: "Authentication required")
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { needsSignIn.close() }

        // CP-F-002 基準：セッション開始に認証が必要なら copilot login が案内され、本文は送信されない。
        await #expect {
            try await needsSignIn.connect(directory: directory)
            try await needsSignIn.send([.text("こんにちは")])
            _ = try await collectTurn(needsSignIn)
        } throws: {
            guard let error = $0 as? AgentError else { return false }
            return error.message.contains("copilot login") && !error.message.contains("CLIが見つかりません")
        }
        #expect(signedOut.requests.map(\.method) == ["initialize", "session/new"])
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
    @Test(.timeLimit(.minutes(1)))
    func sendsTextAndReceivesAnswer() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
        let sessionID = "copilot-text-session"
        let input = "設定について教えて"
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                return .result(["sessionId": sessionID])
            case "session/prompt":
                try receive(CopilotTestACP.textUpdate("# 設定\n", sessionID: sessionID))
                try receive(CopilotTestACP.textUpdate("設定を確認しました。", sessionID: sessionID))
                return .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: directory)
        try await adapter.send([.text(input)])
        let outputs = try await collectTurn(adapter)

        // CP-F-007 基準：指定したディレクトリで会話を始め、その会話へ指定の本文を1回送る。
        let starts = acp.requests.filter { $0.method == "session/new" }
        #expect(starts.count == 1)
        #expect(starts.first?.params["cwd"] as? String == directory)
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.count == 1)
        #expect(prompts.first?.params["sessionId"] as? String == sessionID)
        #expect(prompts.first?.params["prompt"] as? [[String: String]] == [["type": "text", "text": input]])

        // CP-F-007 基準：送った依頼に対応する回答をMarkdownで受け取り、ターンが完了する。
        let answers = outputs.compactMap { output -> AgentMessage? in
            guard case .message(let message) = output, message.role == .answer, message.status == .completed else { return nil }
            return message
        }
        #expect(answers.map(\.content) == [.markdown("# 設定\n設定を確認しました。")])
    }

    // CP-F-003：回答後の追質問を同じACPセッションに送る。
    @Test(.timeLimit(.minutes(1)))
    func reusesACPSessionForFollowUp() async throws {
        let acp = CopilotTestACP()
        let sessionID = "copilot-follow-up-session"
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize": .result(["protocolVersion": 1])
            case "session/new": .result(["sessionId": sessionID])
            case "session/prompt": .result(["stopReason": "end_turn"])
            default: throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }
        try await adapter.connect(directory: FileManager.default.currentDirectoryPath)
        let first = "最初の質問"
        let second = "続きの質問"
        try await adapter.send([.text(first)])
        _ = try await collectTurn(adapter)
        try await adapter.send([.text(second)])
        _ = try await collectTurn(adapter)

        // CP-F-003 基準：会話を作るのは1回だけで、最初の質問と続きが同じセッションに送信順で届く。
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        let prompts = acp.requests.filter { $0.method == "session/prompt" }
        #expect(prompts.compactMap { $0.params["sessionId"] as? String } == [sessionID, sessionID])
        let sent = prompts.compactMap { $0.params["prompt"] as? [[String: String]] }
        #expect(sent == [[["type": "text", "text": first]], [["type": "text", "text": second]]])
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

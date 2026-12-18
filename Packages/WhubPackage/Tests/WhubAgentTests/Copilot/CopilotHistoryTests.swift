import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotHistoryTests {
    private static let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path

    // CP-F-036：同じ作業ディレクトリのCopilotの会話を、ターミナルで始めたものも含めて履歴から選べる。
    @Test(.timeLimit(.minutes(1)))
    func loadsHistoryEntriesFromSessionList() async throws {
        let acp = CopilotTestACP()
        let adapter = acp.makeAdapter { method, _ in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/list":
                let cursor = acp.requests.last?.params["cursor"] as? String
                if cursor == nil {
                    return .result([
                        "sessions": [
                            [
                                "sessionId": "session-book", "cwd": Self.workspace,
                                "title": "AgentBookの相談", "updatedAt": "2026-12-18T10:16:26.688Z",
                            ],
                            [
                                "sessionId": "session-terminal", "cwd": Self.workspace,
                                "title": "ターミナルで開始した会話", "updatedAt": "2026-12-17T09:00:00Z",
                            ],
                        ],
                        "nextCursor": "cursor-2",
                    ])
                }
                return .result(["sessions": [[
                    "sessionId": "session-older", "cwd": Self.workspace, "updatedAt": "2026-12-16T08:00:00Z",
                ]]])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let first = try await adapter.loadHistory(cursor: nil)
        let second = try await adapter.loadHistory(cursor: "cursor-2")

        // CP-F-036 基準：作業ディレクトリを指定した session/list からターミナル開始分も含め取得できる。
        #expect(acp.requests.map(\.method) == ["initialize", "session/list", "session/list"])
        #expect(acp.requests[1].params["cwd"] as? String == Self.workspace)
        #expect(acp.requests[2].params["cursor"] as? String == "cursor-2")
        #expect(first.entries.map(\.id) == ["session-book", "session-terminal"])
        #expect(first.entries.map(\.name) == ["AgentBookの相談", "ターミナルで開始した会話"])
        #expect(first.entries.map(\.directory) == [Self.workspace, Self.workspace])
        #expect(first.nextCursor == "cursor-2")
        #expect(second.entries.map(\.id) == ["session-older"] && second.nextCursor == nil)
    }

    // CP-F-037：履歴が複数ページに分かれていても、同じ会話が重複せずに古い会話までたどれる。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func loadsAdditionalHistoryPagesWithoutDuplicateEntries() async throws {
        // 取得したカーソルで続きを取得し、ページ境界に同じ会話が含まれても一覧には一度だけ出ることを確認する。
    }

    // CP-F-038：過去の会話を開くと依頼と回答が元の順序で表示され、開いただけでは新しい回答の生成が始まらない。
    @Test(.timeLimit(.minutes(1)))
    func restoresExchangesOnResume() async throws {
        let entry = Self.historyEntry(id: "history-1")
        let acp = CopilotTestACP()
        let adapter = Self.makeResumeAdapter(acp: acp, updates: [
            (entry.id, ["sessionUpdate": "session_info_update", "title": "履歴", "updatedAt": "2026-12-18T10:16:26.867Z"]),
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "構成を調べて"]]),
            ("other-session", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "混入しない回答"]]),
            (entry.id, ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "内部思考"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "# 構成\n"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "確認しました"]]),
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "次の一手は？"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "テストを追加します"]]),
        ])
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let snapshot = try await adapter.resume(entry)

        // CP-F-038 基準：session/load のみで元の順に入力と回答を復元し、session/prompt は送らない。
        #expect(acp.requests.map(\.method) == ["initialize", "session/load"])
        #expect(acp.requests[1].params["sessionId"] as? String == entry.id)
        #expect(acp.requests[1].params["cwd"] as? String == Self.workspace)
        #expect(acp.requests[1].params["mcpServers"] is [Any])
        #expect(snapshot.entry == entry)
        #expect(snapshot.exchanges.map(\.status) == [.completed, .completed])
        #expect(snapshot.exchanges.map(\.input) == [[.text("構成を調べて")], [.text("次の一手は？")]])
        #expect(snapshot.exchanges.map(Self.answerMarkdown) == ["# 構成\n確認しました", "テストを追加します"])

        var events = adapter.events.makeAsyncIterator()
        guard case .conversationIDChanged(let id) = await events.next() else {
            Issue.record("再開後に会話ID変更イベントが届かなかった")
            return
        }
        #expect(id == entry.id)
    }

    // CP-F-039：会話を開き直すと過去に指定したスキルが入力として残り、再実行されない。
    @Test(.timeLimit(.minutes(1)))
    func restoresSkillInputsWithoutExecutingThem() async throws {
        let entry = Self.historyEntry(id: "history-skill")
        let acp = CopilotTestACP()
        let adapter = Self.makeResumeAdapter(acp: acp, updates: [
            (entry.id, [
                "sessionUpdate": "available_commands_update",
                "availableCommands": [["name": "sample-skill", "description": "サンプルスキル"]],
            ]),
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "/sample-skill 確認して"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "確認しました"]]),
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "/Users/example/file.txt を読んで"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "読み込みました"]]),
        ])
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let snapshot = try await adapter.resume(entry)

        // CP-F-039 基準：履歴内のスキル入力を .skill として復元し、非スキルパスは文章のまま残し、再実行しない。
        #expect(acp.requests.map(\.method) == ["initialize", "session/load"])
        let skill = AgentSkill(id: "sample-skill", name: "sample-skill", description: "サンプルスキル")
        #expect(snapshot.exchanges.map(\.input) == [
            [.skill(skill), .text("確認して")],
            [.text("/Users/example/file.txt を読んで")],
        ])
    }

    // CP-F-040：復元したツールの操作と結果が対応し、回答本文のないツールだけのやり取りも残る。
    @Test(.timeLimit(.minutes(1)))
    func restoresToolCallsAndSplitsToolOnlyTurnsOnResume() async throws {
        let entry = Self.historyEntry(id: "history-tools")
        let acp = CopilotTestACP()
        let adapter = Self.makeResumeAdapter(acp: acp, updates: [
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "設定ファイルを確認して"]]),
            (entry.id, [
                "sessionUpdate": "tool_call", "toolCallId": "read-1", "title": "Viewing config.yml",
                "kind": "read", "status": "pending", "rawInput": ["path": "/workspace/config.yml"],
            ]),
            (entry.id, [
                "sessionUpdate": "tool_call_update", "toolCallId": "read-1",
                "status": "completed", "rawOutput": ["content": "mode: safe"],
            ]),
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "結果を一言で"]]),
            (entry.id, [
                "sessionUpdate": "tool_call", "toolCallId": "run-1", "title": "Run check",
                "kind": "execute", "status": "in_progress",
            ]),
            (entry.id, [
                "sessionUpdate": "tool_call_update", "toolCallId": "run-1",
                "status": "failed", "rawOutput": ["message": "Exit code 1"],
            ]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "問題を確認しました"]]),
        ])
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let snapshot = try await adapter.resume(entry)

        // CP-F-040 基準：ツールIDごとの成否・結果を復元し、回答のないツールだけのやり取りも独立して残る。
        try #require(snapshot.exchanges.count == 2)
        #expect(snapshot.exchanges.map(\.input) == [[.text("設定ファイルを確認して")], [.text("結果を一言で")]])
        #expect(snapshot.exchanges.map(Self.answerMarkdown) == [nil, "問題を確認しました"])

        let firstTool = try #require(Self.toolUses(snapshot.exchanges[0]).first)
        #expect(firstTool.id == "read-1" && firstTool.tool.name == "Viewing config.yml" && firstTool.status == .completed)
        #expect(firstTool.result?.contains(.text("mode: safe")) == true)

        let secondTool = try #require(Self.toolUses(snapshot.exchanges[1]).first)
        #expect(secondTool.id == "run-1" && secondTool.tool.name == "Run check" && secondTool.status == .failed)
        #expect(secondTool.result?.contains(.text("Exit code 1")) == true)
    }

    // CP-F-041：会話を開き直しても追送は元の依頼に対応し、進捗メッセージは最終回答と区別される。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func restoresAdditionalInputsAndProgressOnOriginalExchange() async throws {
        // 追送が別の依頼に分かれず、途中の応答と確定済みの回答が元の区分で復元されることを確認する。
    }

    // CP-F-042：復元した会話に続けて送信すると、新しい会話に切り替わらず同じ会話に回答が追加される。
    @Test(.timeLimit(.minutes(1)))
    func appendsFollowUpAnswerToResumedConversation() async throws {
        let entry = Self.historyEntry(id: "history-continue")
        let acp = CopilotTestACP()
        let adapter = Self.makeResumeAdapter(acp: acp, updates: [
            (entry.id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "最初の質問"]]),
            (entry.id, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "最初の回答"]]),
        ], followUpAnswer: "続きの回答")
        let runtime = AgentRuntime(makeAdapter: { _ in adapter })
        defer { runtime.shutdown() }

        let initial = try await runtime.create(kind: .copilot, directory: Self.workspace)
        let resumeCommand = AgentCommand(action: .resume(entry))
        _ = try runtime.execute(sessionID: initial.id, command: resumeCommand)
        let resumed = try await waitForState(runtime: runtime, sessionID: initial.id) {
            $0.commands.first(where: { $0.id == resumeCommand.id })?.status != .accepted
        }
        try #require(resumed.commands.first(where: { $0.id == resumeCommand.id })?.status == .completed)

        _ = try runtime.execute(sessionID: initial.id, command: AgentCommand(action: .send([.text("続きの質問")])))
        let completed = try await waitForState(runtime: runtime, sessionID: initial.id) {
            $0.exchanges.count == 2 && !$0.isRunning
        }

        // CP-F-042 基準：session/new を起こさず再開済みセッションIDへ送信し、履歴の後ろに回答が追加される。
        #expect(acp.requests.map(\.method) == ["initialize", "session/load", "session/prompt"])
        #expect(acp.requests[2].params["sessionId"] as? String == entry.id)
        #expect(completed.conversationID == entry.id)
        #expect(completed.exchanges.map(\.input) == [[.text("最初の質問")], [.text("続きの質問")]])
        #expect(completed.exchanges.map(\.status) == [.completed, .completed])
        #expect(completed.exchanges.map(Self.answerMarkdown) == ["最初の回答", "続きの回答"])
    }

    // CP-F-043：会話が見つからない場合や復元に失敗した場合は理由が分かり、空の新規会話が再開結果として表示されない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func failsResumeWithoutStartingNewConversation() async throws {
        // 履歴取得時の理由が再開エラーに残り、session/newや空の復元結果で成功扱いにしないことを確認する。
    }

    private static func makeResumeAdapter(
        acp: CopilotTestACP,
        updates: [(sessionID: String, update: [String: Any])],
        followUpAnswer: String? = nil
    ) -> CopilotAdapter {
        acp.makeAdapter { method, receive in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/load":
                for item in updates {
                    try receive(CopilotTestACP.sessionUpdate(item.update, sessionID: item.sessionID))
                }
                return .result([:])
            case "session/prompt":
                guard let followUpAnswer, let id = acp.requests.last?.params["sessionId"] as? String else {
                    throw AgentError(.unsupported, "想定外のACP要求: \(method)")
                }
                try receive(CopilotTestACP.textUpdate(followUpAnswer, sessionID: id))
                return .result(["stopReason": "end_turn"])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
    }

    private func waitForState(
        runtime: AgentRuntime,
        sessionID: UUID,
        until condition: (AgentSessionState) -> Bool
    ) async throws -> AgentSessionState {
        var state = try runtime.state(sessionID: sessionID)
        while !condition(state) {
            state = try await runtime.changes(sessionID: sessionID, after: state.revision)
            if state.isClosed { break }
        }
        return state
    }

    private static func historyEntry(id: String) -> AgentHistoryEntry {
        AgentHistoryEntry(id: id, name: "履歴", preview: nil, directory: workspace,
                          updatedAt: Date(timeIntervalSince1970: 1_765_104_552))
    }

    private static func answerMarkdown(_ exchange: AgentExchange) -> String? {
        for output in exchange.outputs {
            if case .message(let message) = output, message.role == .answer,
               case .markdown(let text) = message.content {
                return text
            }
        }
        return nil
    }

    private static func toolUses(_ exchange: AgentExchange) -> [AgentToolUse] {
        exchange.outputs.compactMap { output in
            if case .toolUse(let toolUse) = output { return toolUse }
            return nil
        }
    }
}

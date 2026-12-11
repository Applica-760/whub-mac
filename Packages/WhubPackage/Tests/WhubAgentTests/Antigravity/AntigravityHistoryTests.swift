import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AntigravityHistoryTests {
    private static let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path

    // AG-F-014：過去のAntigravityの会話を履歴一覧から取得できる。
    @Test(.timeLimit(.minutes(1)))
    func loadsHistoryEntriesFromSessionList() async throws {
        var sentMethods: [String] = []
        var listParams: [[String: Any]] = []
        let adapter = AntigravityAdapter(request: { method, params, _ in
            sentMethods.append(method)
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/list":
                listParams.append(params)
                if params["cursor"] == nil {
                    return [
                        "sessions": [[
                            "sessionId": "session-a",
                            "cwd": Self.workspace,
                            "title": "履歴テストの相談",
                            "updatedAt": "2026-12-07T10:49:12Z",
                        ]],
                        "nextCursor": "cursor-2",
                    ]
                }
                return ["sessions": [["sessionId": "session-b", "cwd": Self.workspace, "updatedAt": "2026-12-06T09:00:00Z"]]]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        #expect(sentMethods == ["initialize"])

        let first = try await adapter.loadHistory(cursor: nil)
        #expect(listParams[0]["cwd"] as? String == Self.workspace)
        #expect(first.nextCursor == "cursor-2")
        #expect(first.entries.count == 1)
        #expect(first.entries[0].id == "session-a")
        #expect(first.entries[0].name == "履歴テストの相談")
        #expect(first.entries[0].directory == Self.workspace)
        #expect(first.entries[0].updatedAt == ISO8601DateFormatter().date(from: "2026-12-07T10:49:12Z"))

        let second = try await adapter.loadHistory(cursor: "cursor-2")
        #expect(listParams[1]["cursor"] as? String == "cursor-2")
        #expect(second.nextCursor == nil)
        #expect(second.entries.map(\.id) == ["session-b"])
    }

    // AG-F-015：履歴一覧から会話を開くと、その会話の送信内容と回答が復元される。
    @Test(.timeLimit(.minutes(1)))
    func restoresExchangesOnResume() async throws {
        let entry = Self.historyEntry(id: "history-1")
        var sentMethods: [String] = []
        var loadParams: [String: Any]?
        let adapter = AntigravityAdapter(request: { method, params, receive in
            sentMethods.append(method)
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/load":
                loadParams = params
                for (sessionID, update) in [
                    ("history-1", ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "構成を調べて"]]),
                    ("other-session", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "混入しない回答"]]),
                    ("history-1", ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "内部思考"]]),
                    ("history-1", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "# 構成\n"]]),
                    ("history-1", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "確認しました"]]),
                    ("history-1", ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "次の一手は？"]]),
                    ("history-1", ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "テストを追加します"]]),
                ] as [(String, [String: Any])] {
                    try receive(try Self.updateLine(sessionID: sessionID, update: update))
                }
                return ["sessionId": entry.id]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let snapshot = try await adapter.resume(entry)

        #expect(sentMethods == ["initialize", "session/load"])
        #expect(loadParams?["sessionId"] as? String == entry.id)
        #expect(loadParams?["cwd"] as? String == Self.workspace)
        #expect(loadParams?["mcpServers"] is [Any])
        #expect(snapshot.entry == entry)
        #expect(snapshot.exchanges.count == 2)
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

    // AG-F-015 境界条件：作業ディレクトリ不一致や再開済みセッションでは session/load を送らず拒否する。
    @Test(.timeLimit(.minutes(1)))
    func rejectsResumeWithMismatchedDirectoryOrActiveSession() async throws {
        var loadCalls = 0
        let adapter = AntigravityAdapter(request: { method, _, _ in
            switch method {
            case "initialize": return ["protocolVersion": 1]
            case "session/load":
                loadCalls += 1
                return ["sessionId": "history-1"]
            default: throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        await #expect(throws: AgentError.self) {
            _ = try await adapter.resume(Self.historyEntry(id: "other", directory: "/different/directory"))
        }
        #expect(loadCalls == 0)

        let valid = Self.historyEntry(id: "history-1")
        _ = try await adapter.resume(valid)
        await #expect(throws: AgentError.self) {
            _ = try await adapter.resume(valid)
        }
        #expect(loadCalls == 1)
    }

    // AG-F-016：復元した会話に続けて送信すると、同じ会話に回答が追加される。
    @Test(.timeLimit(.minutes(1)))
    func appendsFollowUpAnswerToResumedConversation() async throws {
        let entry = Self.historyEntry(id: "history-continue")
        var sentMethods: [String] = []
        var promptSessionID: String?
        let adapter = AntigravityAdapter(request: { method, params, receive in
            sentMethods.append(method)
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/load":
                try receive(try Self.updateLine(sessionID: entry.id, update: [
                    "sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "最初の質問"],
                ]))
                try receive(try Self.updateLine(sessionID: entry.id, update: [
                    "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "最初の回答"],
                ]))
                return ["sessionId": entry.id]
            case "session/prompt":
                promptSessionID = params["sessionId"] as? String
                try receive(try Self.updateLine(sessionID: entry.id, update: [
                    "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "続きの回答"],
                ]))
                return ["stopReason": "end_turn"]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        let runtime = AgentRuntime(makeAdapter: { _ in adapter })
        defer { runtime.shutdown() }

        let initial = try await runtime.create(kind: .antigravity, directory: Self.workspace)
        #expect(initial.conversationID == nil)

        let resumeCommand = AgentCommand(action: .resume(entry))
        _ = try runtime.execute(sessionID: initial.id, command: resumeCommand)
        let resumed = try await waitForState(runtime: runtime, sessionID: initial.id) {
            $0.commands.first(where: { $0.id == resumeCommand.id })?.status != .accepted
        }
        #expect(resumed.commands.first(where: { $0.id == resumeCommand.id })?.status == .completed)
        #expect(resumed.conversationID == entry.id)

        _ = try runtime.execute(sessionID: initial.id, command: AgentCommand(action: .send([.text("続きの質問")])))
        let completed = try await waitForState(runtime: runtime, sessionID: initial.id) {
            $0.exchanges.count == 2 && !$0.isRunning
        }

        #expect(sentMethods == ["initialize", "session/load", "session/prompt"])
        #expect(promptSessionID == entry.id)
        #expect(completed.conversationID == entry.id)
        #expect(completed.exchanges.map(\.input) == [[.text("最初の質問")], [.text("続きの質問")]])
        #expect(completed.exchanges.map(\.status) == [.completed, .completed])
        #expect(completed.exchanges.map(Self.answerMarkdown) == ["最初の回答", "続きの回答"])
    }

    // AG-F-020：履歴復元時にツール呼び出しを復元し、ツールのみのターンも独立したやり取りとして扱う。
    @Test(.timeLimit(.minutes(1)))
    func restoresToolCallsAndSplitsToolOnlyTurnsOnResume() async throws {
        let entry = Self.historyEntry(id: "history-tools")
        let adapter = AntigravityAdapter(request: { method, _, receive in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/load":
                for update: [String: Any] in [
                    ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "設定ファイルを確認して"]],
                    ["sessionUpdate": "tool_call", "toolCallId": "read-1", "title": "設定ファイルを読む", "kind": "read", "status": "pending"],
                    ["sessionUpdate": "tool_call_update", "toolCallId": "read-1", "status": "completed"],
                    ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "結果を一言で"]],
                    ["sessionUpdate": "tool_call", "toolCallId": "run-1", "title": "検証を実行", "kind": "execute", "status": "failed"],
                    ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "問題ありません"]],
                ] {
                    try receive(try Self.updateLine(sessionID: entry.id, update: update))
                }
                return ["sessionId": entry.id]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let snapshot = try await adapter.resume(entry)

        try #require(snapshot.exchanges.count == 2)
        #expect(snapshot.exchanges.map(\.status) == [.completed, .completed])
        #expect(snapshot.exchanges.map(\.input) == [[.text("設定ファイルを確認して")], [.text("結果を一言で")]])
        #expect(snapshot.exchanges.map(Self.answerMarkdown) == [nil, "問題ありません"])

        let firstTools = Self.toolUses(snapshot.exchanges[0])
        try #require(firstTools.count == 1)
        #expect(firstTools[0].id == "read-1")
        #expect(firstTools[0].tool.name == "設定ファイルを読む")
        #expect(firstTools[0].status == .completed)

        let secondTools = Self.toolUses(snapshot.exchanges[1])
        try #require(secondTools.count == 1)
        #expect(secondTools[0].id == "run-1")
        #expect(secondTools[0].tool.name == "検証を実行")
        #expect(secondTools[0].status == .failed)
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

    private static func historyEntry(id: String, directory: String = workspace) -> AgentHistoryEntry {
        AgentHistoryEntry(id: id, name: "履歴", preview: nil, directory: directory,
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

    private static func updateLine(sessionID: String, update: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": ["sessionId": sessionID, "update": update],
        ])
    }
}

// テスト一覧:
// - streamedTextIsReplacedByCompletedAssistant(): [CC-F-001]
// - toolResultCompletesMatchingToolUse(): [CC-F-002]

import Testing
@testable import WhubAgent

// # Claude Codeの要求仕様
//
// ## 機能要件
//
// ### 受信
@Suite @MainActor
struct ClaudeCodeReceivingTests {
    // #### CC-F-001：部分応答を確定した応答で置き換える
    // - 前提：Claude Codeが応答を生成している
    // - 操作：部分応答の後に、確定した応答を受信する
    // - 期待結果：同じ本文が1つだけ表示され、確定した内容になる
    // - 対応テスト：`whubTests/Features/Agent/Store/ClaudeCodeReceivingTests.swift / ClaudeCodeReceivingTests.streamedTextIsReplacedByCompletedAssistant()`（1つのテキストブロックの置き換えと回答の推定を検証）
    @Test func streamedTextIsReplacedByCompletedAssistant() throws {
        var turn = ClaudeCodeTurn()

        _ = turn.stream(["type": "message_start", "message": ["id": "m1"]])
        _ = turn.stream(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])
        _ = turn.stream(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hel"]])
        _ = turn.complete(["id": "m1", "content": [["type": "text", "text": "Hello"]]])
        turn.inferFinalAnswerIfNeeded()

        let item = try #require(turn.items.first)
        #expect(turn.items.count == 1)
        #expect(item.text == "Hello")
        #expect(item.status == .completed && item.isAnswer)
    }

    // #### CC-F-002：ツールの結果を対応する呼び出しに表示する
    // - 前提：1つの応答で複数のツールが呼び出されている
    // - 操作：各ツールの結果を、呼び出しと異なる順序で受信する
    // - 期待結果：結果がそれぞれの呼び出しに表示され、エラーの結果は失敗として表示される
    // - 対応テスト：`whubTests/Features/Agent/Store/ClaudeCodeReceivingTests.swift / ClaudeCodeReceivingTests.toolResultCompletesMatchingToolUse()`
    @Test func toolResultCompletesMatchingToolUse() {
        var turn = ClaudeCodeTurn()
        _ = turn.complete(["id": "m1", "content": [
            ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]],
            ["type": "tool_use", "id": "t2", "name": "Read", "input": ["file_path": "/a"]]
        ]])

        let completed = [
            turn.completeTool(["tool_use_id": "t2", "content": "missing", "is_error": true]),
            turn.completeTool(["tool_use_id": "t1", "content": [["type": "text", "text": "a.txt"]]]),
            turn.completeTool(["tool_use_id": "unknown", "content": "x"])
        ]

        #expect(completed == ["t2", "t1", nil])
        #expect(turn.items.map(\.status) == [.completed, .failed])
        #expect(turn.items.map(\.result) == ["a.txt", "missing"])
    }
}

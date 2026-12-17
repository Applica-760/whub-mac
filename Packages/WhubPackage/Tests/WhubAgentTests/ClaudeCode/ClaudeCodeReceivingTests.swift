import Testing
@testable import WhubAgent

@Suite @MainActor
struct ClaudeCodeReceivingTests {
    // CC-F-001：部分応答のあとに確定応答を受信すると、同じ本文が1件の確定回答に置き換わる。
    // 未検証：複数ブロックを含む応答全体やAdapter経由のストリーム配信。
    @Test func streamedTextIsReplacedByCompletedAssistant() throws {
        var turn = ClaudeCodeTurn()

        _ = turn.stream(["type": "message_start", "message": ["id": "m1"]])
        _ = turn.stream(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])
        _ = turn.stream(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hel"]])
        _ = turn.complete(["id": "m1", "content": [["type": "text", "text": "Hello"]]])
        turn.inferFinalAnswerIfNeeded()

        // CC-F-001 基準：部分応答が重複せず1件のまま確定テキストへ置き換わり、最終回答になる。
        let item = try #require(turn.items.first)
        #expect(turn.items.count == 1)
        #expect(item.text == "Hello")
        #expect(item.status == .completed && item.isAnswer)
    }

    // CC-F-002：複数ツールの結果が順不同で届いても、対応するツール呼び出しへ結果と成功・失敗状態が反映される。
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

        // CC-F-002 基準：各結果が tool_use_id ごとに紐づき、未知IDは無視され、エラー結果は .failed になる。
        #expect(completed == ["t2", "t1", nil])
        #expect(turn.items.map(\.status) == [.completed, .failed])
        #expect(turn.items.map(\.result) == ["a.txt", "missing"])
    }
}

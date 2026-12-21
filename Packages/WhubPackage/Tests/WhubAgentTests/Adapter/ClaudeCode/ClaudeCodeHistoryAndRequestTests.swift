import Foundation
import Testing
@testable import WhubAgent

// CC-F-003：現在の作業フォルダの会話一覧を新しい順で取得できる。
// CC-F-010：再開した会話に続けて送信すると、以前の文脈を引き継いだ応答が返る。
// CC-F-011：切断後の送信で同じ会話に再接続し、文脈を引き継いだ応答が返る。
// 未作成：CC-F-003、CC-F-010、CC-F-011（手動確認済み）
@Suite @MainActor
struct ClaudeCodeHistoryAndRequestTests {
    // CC-F-005：並列ツール呼び出しを含む会話を再開しても、すべてのツール結果が欠落しない。
    // 未検証：履歴JSONL読み込みから表示までの結合経路（会話経路の組み立てのみ検証）。
    @Test func conversationRecoversParallelToolResults() {
        let records = [
            user("u1", parent: nil, "run"),
            assistant("a1", parent: "u1", message: "m1", [["type": "tool_use", "id": "t1", "name": "Bash", "input": [:]]]),
            assistant("a2", parent: "a1", message: "m1", [["type": "tool_use", "id": "t2", "name": "Read", "input": [:]]]),
            user("r1", parent: "a1", [["type": "tool_result", "tool_use_id": "t1", "content": "one"]]),
            user("r2", parent: "a2", [["type": "tool_result", "tool_use_id": "t2", "content": "two"]]),
            assistant("a3", parent: "r2", message: "m2", [["type": "text", "text": "done"]])
        ]

        let ids = ClaudeCodeHistory.conversation(records).compactMap { $0["uuid"] as? String }

        // CC-F-005 基準：並列ツール呼び出しと両方の結果がすべて会話経路に含まれる。
        #expect(ids == ["u1", "a1", "a2", "r1", "r2", "a3"])
    }

    // CC-F-006：途中から巻き戻して続けた会話を再開すると、最後に続けた枝だけが表示される。
    @Test func conversationFollowsLastBranchInFile() {
        let records = [
            user("u1", parent: nil, "first"),
            assistant("a1", parent: "u1", message: "m1", [["type": "text", "text": "answer"]]),
            user("u2", parent: "a1", "abandoned"),
            assistant("a2", parent: "u2", message: "m2", [["type": "text", "text": "old"]]),
            user("u3", parent: "a1", "retry"),
            assistant("a3", parent: "u3", message: "m3", [["type": "text", "text": "new"]]),
            ["type": "last-prompt", "lastPrompt": "abandoned", "leafUuid": "a2"]
        ]

        let ids = ClaudeCodeHistory.conversation(records).compactMap { $0["uuid"] as? String }

        // CC-F-006 基準：破棄した枝を除き、最後に続けた枝（u3・a3）だけが会話経路に残る。
        #expect(ids == ["u1", "a1", "u3", "a3"])
    }

    // CC-F-007：再開した会話でSkillの実行は入力として残り、CLI内コマンドとその出力は表示しない。
    @Test func exchangesKeepSkillsAndSkipLocalCommands() throws {
        var caveat = user("c", parent: nil, "<local-command-caveat>Caveat</local-command-caveat>")
        caveat["isMeta"] = true
        var body = user("b", parent: "s", [["type": "text", "text": "Base directory for this skill: /review"]])
        body["isMeta"] = true
        let records = [
            caveat,
            user("l", parent: "c", "<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>"),
            user("o", parent: "l", "<local-command-stdout>Set model</local-command-stdout>"),
            user("s", parent: "o", "<command-message>review</command-message>\n<command-name>/review</command-name>\n<command-args>check diff</command-args>"),
            body,
            assistant("a", parent: "b", message: "m1", [["type": "text", "text": "ok"]])
        ]

        let exchanges = try ClaudeCodeMapping.exchanges(records)

        // CC-F-007 基準：/model とその出力が除外され、/review が .skill 入力と引数の1件のやり取りとして復元される。
        let exchange = try #require(exchanges.first)
        #expect(exchanges.count == 1)
        #expect(exchange.input == [.skill(AgentSkill(id: "review", name: "review", description: "")), .text("check diff")])
        #expect(exchange.answers.map(\.id) == ["m1:0"])
        #expect(exchange.status == .completed)
    }

    // CC-F-008：ツール実行中に中断した会話を再開すると、そのやり取りと未完了ツールが中断状態になる。
    @Test func interruptedExchangeMarksUnfinishedTools() throws {
        let records = [
            user("u1", parent: nil, "count"),
            assistant("a1", parent: "u1", message: "m1", [["type": "tool_use", "id": "t1", "name": "Bash", "input": [:]]]),
            user("i", parent: "a1", [["type": "text", "text": "[Request interrupted by user for tool use]"]]),
            user("u2", parent: "i", "next"),
            assistant("a2", parent: "u2", message: "m2", [["type": "text", "text": "AFTER"]])
        ]

        let exchanges = try ClaudeCodeMapping.exchanges(records)

        // CC-F-008 基準：中断したやり取りと結果のないツールが .interrupted になり、後続は .completed になる。
        #expect(exchanges.map(\.status) == [.interrupted, .completed])
        guard case .toolUse(let tool) = try #require(exchanges.first?.outputs.first) else {
            Issue.record("Expected tool use"); return
        }
        #expect(tool.status == .interrupted)
        #expect(exchanges.last?.input == [.text("next")])
    }

    // CC-F-009：履歴の画像入力は復元し、未対応の入力種別を含む会話は欠落させずエラーにする。
    @Test func historyInputConvertsImagesAndRejectsUnknownTypes() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let image = user("u1", parent: nil, [
            ["type": "text", "text": "look"],
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]]
        ])

        let input = try #require(try ClaudeCodeMapping.exchanges([image]).first?.input)

        // CC-F-009 基準：テキストとPNG画像が入力に復元され、未知の入力種別は AgentError になる。
        #expect(input.first == .text("look"))
        guard case .image(let attachment) = input.last else {
            Issue.record("Expected image input"); return
        }
        #expect(attachment.data == png && attachment.mediaType == "image/png")
        #expect(throws: AgentError.self) {
            try ClaudeCodeMapping.exchanges([user("u2", parent: nil, [["type": "document"]])])
        }
    }

    // CC-F-004：履歴一覧の表示名は利用者設定名を自動生成名より優先し、名前もプロンプトもない会話は除外する。
    @Test func historyEntryUsesNewestNamesAndSkipsUnnamedSessions() throws {
        let date = Date(timeIntervalSince1970: 0)
        let head: [[String: Any]] = [["type": "ai-title", "aiTitle": "Old"], ["type": "last-prompt", "lastPrompt": "first"]]
        let tail: [[String: Any]] = [["type": "ai-title", "aiTitle": "Auto"], ["type": "custom-title", "customTitle": "Named"],
                                     ["type": "last-prompt", "lastPrompt": "latest"]]

        let named = try #require(ClaudeCodeMapping.historyEntry(id: "s1", directory: "/p", updatedAt: date, head: head, tail: tail))
        let generated = try #require(ClaudeCodeMapping.historyEntry(id: "s2", directory: "/p", updatedAt: date, head: head,
                                                                    tail: [["type": "ai-title", "aiTitle": "Auto"]]))
        let unnamed = ClaudeCodeMapping.historyEntry(id: "s3", directory: "/p", updatedAt: date,
                                                    head: [user("u", parent: nil, "hello")], tail: [])

        // CC-F-004 基準：custom-title が ai-title より優先され、最新プロンプトがプレビューになり、無名会話は nil になる。
        #expect(named.name == "Named" && named.preview == "latest")
        #expect(generated.name == "Auto" && generated.preview == "first")
        #expect(unnamed == nil)
    }

    // CC-F-012：承認・拒否および複数選択の質問回答をClaude Code形式へ変換し、未回答の質問は拒否する。
    // 未検証：Adapter経由の control_request / control_response 送受信（変換処理のみ検証）。
    @Test func questionsAndApprovalsKeepProtocolSpecificResponses() throws {
        let questionInput: [String: Any] = ["questions": [["question": "Which?", "header": "Pick", "multiSelect": true,
            "options": [["label": "A", "description": "a"], ["label": "B", "description": "b"]]]]]
        let writeInput: [String: Any] = ["file_path": "/a", "content": "x"]
        let question = try ClaudeCodeMapping.request(["tool_name": "AskUserQuestion", "input": questionInput], controlID: "c1")
        let approval = try ClaudeCodeMapping.request(["tool_name": "Write", "display_name": "Write", "input": writeInput], controlID: "c2")

        let answered = try ClaudeCodeMapping.response(.answers(["Which?": "A, B"]), to: question, input: questionInput)
        let allowed = try ClaudeCodeMapping.response(.approval(allow: true), to: approval, input: writeInput)
        let denied = try ClaudeCodeMapping.response(.approval(allow: false), to: approval, input: writeInput)

        // CC-F-012 基準：質問回答・許可・拒否がプロトコル応答と結果状態に変換され、空回答は AgentError になる。
        guard case .questions(let questions) = question.kind else {
            Issue.record("Expected questions"); return
        }
        #expect(question.id == "request:c1" && questions.first?.isMultiSelect == true)
        #expect((answered.result["updatedInput"] as? [String: Any])?["answers"] as? [String: String] == ["Which?": "A, B"])
        #expect(answered.outcome == .answered)
        #expect(allowed.result["behavior"] as? String == "allow" && allowed.outcome == .accepted)
        #expect((allowed.result["updatedInput"] as? [String: Any])?["file_path"] as? String == "/a")
        #expect(denied.result["behavior"] as? String == "deny" && denied.outcome == .declined)
        #expect(throws: AgentError.self) {
            try ClaudeCodeMapping.response(.answers(["Which?": " "]), to: question, input: questionInput)
        }
    }

    // CC-F-013：取得済みSkillを指定順に /name 形式へ変換し、未取得Skillは拒否する。
    // 未検証：Adapter経由の送信（送信形式への変換のみ検証）。
    @Test func skillInputIsSentAsSlashCommand() throws {
        let review = AgentSkill(id: "review", name: "review", description: "")
        let simplify = AgentSkill(id: "simplify", name: "simplify", description: "")

        let payload = try ClaudeCodeMapping.input([.text("$review check diff"), .skill(review)], skills: [review, simplify])

        // CC-F-013 基準：本文の $name を除き、選択順に /name を並べる。未取得Skillはエラーになる。
        #expect(payload.first?["text"] as? String == "/review check diff")
        let multiple = try ClaudeCodeMapping.input(
            [.text("$simplify check diff $review"), .skill(review), .skill(simplify)],
            skills: [review, simplify]
        )
        #expect(multiple.first?["text"] as? String == "/review /simplify check diff")
        #expect(throws: AgentError.self) {
            try ClaudeCodeMapping.input([.skill(review)], skills: [])
        }
    }

    @Test func imageInputIsSentAsBase64Content() throws {
        let image = try WhubAgent.AgentImageAttachment(data: Data([1, 2, 3]), mediaType: "image/png")
        let payload = try ClaudeCodeMapping.input([.text("Describe this"), .image(image)], skills: [])
        #expect(payload.count == 2)
        #expect(payload.first?["text"] as? String == "Describe this")
        #expect(payload.last?["type"] as? String == "image")
        #expect(payload.last?["source"] as? [String: String] == [
            "type": "base64", "media_type": "image/png", "data": "AQID"
        ])
        let imageOnly = try ClaudeCodeMapping.input([.image(image)], skills: [])
        #expect(imageOnly.count == 1)
        #expect(imageOnly.first?["type"] as? String == "image")
    }

    private func user(_ id: String, parent: String?, _ content: Any) -> [String: Any] {
        ["type": "user", "uuid": id, "parentUuid": parent as Any, "message": ["role": "user", "content": content]]
    }

    private func assistant(_ id: String, parent: String, message: String, _ content: [[String: Any]]) -> [String: Any] {
        ["type": "assistant", "uuid": id, "parentUuid": parent, "message": ["id": message, "role": "assistant", "content": content]]
    }
}

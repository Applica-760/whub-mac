enum AntigravityMapping {
    static func prompt(_ input: [AgentInput]) throws -> [[String: String]] {
        guard !input.isEmpty else { throw AgentError(.invalidInput, "入力が空です。") }
        return try input.map { part in
            switch part {
            case .text(let text): ["type": "text", "text": text]
            case .image: throw AgentError(.unsupported, "Antigravityの画像入力には対応していません。")
            case .skill: throw AgentError(.unsupported, "Antigravityのスキル入力には対応していません。")
            }
        }
    }

    static func answerChunk(_ params: [String: Any], sessionID: String) -> String? {
        guard params["sessionId"] as? String == sessionID,
              let update = params["update"] as? [String: Any],
              update["sessionUpdate"] as? String == "agent_message_chunk",
              let content = update["content"] as? [String: Any],
              content["type"] as? String == "text" else { return nil }
        return content["text"] as? String
    }
}

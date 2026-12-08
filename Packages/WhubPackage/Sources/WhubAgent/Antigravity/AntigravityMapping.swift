import Foundation

enum AntigravityMapping {
    static func prompt(_ input: [AgentInput]) throws -> [[String: String]] {
        guard !input.isEmpty else { throw AgentError(.invalidInput, "入力が空です。") }
        return try input.map { part in
            switch part {
            case .text(let text): ["type": "text", "text": text]
            case .image(let attachment):
                ["type": "image", "mimeType": attachment.mediaType, "data": attachment.data.base64EncodedString()]
            case .skill: throw AgentError(.unsupported, "Antigravityのスキル入力には対応していません。")
            }
        }
    }

    static func toolUse(id: String, update: [String: Any], previous: AgentToolUse?) -> AgentToolUse? {
        guard let title = update["title"] as? String ?? previous?.tool.name else { return nil }
        let status: AgentExecutionStatus = switch update["status"] as? String {
        case "pending", "in_progress": .running
        case "completed": .completed
        case "failed": .failed
        default: previous?.status ?? .running
        }
        return AgentToolUse(id: id, tool: AgentTool(name: title), arguments: nil, result: nil, status: status)
    }
}

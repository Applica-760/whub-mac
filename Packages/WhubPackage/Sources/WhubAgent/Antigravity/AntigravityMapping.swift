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

    static func requestID(_ rpcID: Any) -> String { "request:" + AgentJSON.pretty(rpcID) }

    static func request(method: String, params: [String: Any], rpcID: Any) throws -> AgentRequest {
        guard method == "session/request_permission" else {
            throw AgentError(.unsupported, "未対応の要求です: \(method)")
        }
        guard let toolCall = params["toolCall"] as? [String: Any] else {
            throw AgentError(.adapterFailed, "承認要求の形式が不正です。")
        }
        let rawInput = toolCall["rawInput"] as? [String: Any]
        return AgentRequest(
            id: requestID(rpcID),
            kind: .approval(AgentApprovalRequest(
                reason: toolCall["title"] as? String,
                command: rawInput?["command"] as? String,
                directory: nil,
                changePreview: nil,
                permissionsDescription: nil,
                details: AgentJSON.pretty(params)
            ))
        )
    }

    static func response(_ response: AgentResponse, to request: AgentRequest,
                         params: [String: Any]) throws -> (result: [String: Any], outcome: AgentRequestOutcome) {
        guard case (.approval, .approval(let allow)) = (request.kind, response) else {
            throw AgentError(.invalidInput, "要求に対応する種類の回答を指定してください。")
        }
        let targetKind = allow ? "allow_once" : "reject_once"
        let options = params["options"] as? [[String: Any]] ?? []
        guard let optionID = options.first(where: { $0["kind"] as? String == targetKind })?["optionId"] as? String else {
            throw AgentError(.adapterFailed, "承認要求の選択肢を確認できませんでした。")
        }
        return (["outcome": ["outcome": "selected", "optionId": optionID]], allow ? .accepted : .declined)
    }
}

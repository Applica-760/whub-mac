import Foundation

enum CopilotMapping {
    static func message(_ data: [String: Any]) -> AgentMessage? {
        guard let id = data["messageId"] as? String, !id.isEmpty,
              let content = data["content"] as? String, !content.isEmpty,
              let toolRequests = data["toolRequests"] as? [[String: Any]] else { return nil }
        let isAnswer = toolRequests.isEmpty
        return AgentMessage(id: id, role: isAnswer ? .answer : .progress,
                            title: isAnswer ? "回答" : "進捗メッセージ", content: .markdown(content), status: .completed)
    }

    static func toolUse(id: String, update: [String: Any], previous: AgentToolUse?) -> AgentToolUse? {
        guard let title = update["title"] as? String ?? previous?.tool.name else { return nil }
        let status: AgentExecutionStatus = switch update["status"] as? String {
        case "pending", "in_progress": .running
        case "completed": .completed
        case "failed": .failed
        default: previous?.status ?? .running
        }
        let input = update["rawInput"].flatMap { $0 is NSNull ? nil : AgentContent.code(AgentJSON.pretty($0)) }
        let output = update["rawOutput"].flatMap { $0 is NSNull ? nil : [toolResult($0)] }
        return AgentToolUse(id: id, tool: AgentTool(name: title), arguments: input ?? previous?.arguments,
                            result: output ?? previous?.result, status: status)
    }

    static func approvalRequest(params: [String: Any], rpcID: Any) -> AgentRequest? {
        guard let toolCall = params["toolCall"] as? [String: Any] else { return nil }
        let options = (params["options"] as? [[String: Any]] ?? []).compactMap { entry -> AgentApprovalRequest.Option? in
            guard let id = entry["optionId"] as? String, !id.isEmpty,
                  let label = entry["name"] as? String, !label.isEmpty,
                  let kind = entry["kind"] as? String else { return nil }
            return AgentApprovalRequest.Option(id: id, label: label, isAllow: kind.hasPrefix("allow"))
        }
        let approval = AgentApprovalRequest(
            reason: toolCall["title"] as? String,
            command: (toolCall["rawInput"] as? [String: Any])?["command"] as? String,
            directory: nil, changePreview: nil, permissionsDescription: nil,
            details: AgentJSON.pretty(params), options: options
        )
        return AgentRequest(id: "request:" + AgentJSON.pretty(rpcID), kind: .approval(approval))
    }

    static func approvalResponse(_ response: AgentResponse,
                                 for request: AgentRequest) throws -> (result: [String: Any], outcome: AgentRequestOutcome) {
        switch (request.kind, response) {
        case (.approval(let approval), .approvalOption(let optionID)):
            guard let option = approval.options.first(where: { $0.id == optionID }) else {
                throw AgentError(.invalidInput, "承認要求の選択肢から選んでください。")
            }
            return (["outcome": ["outcome": "selected", "optionId": option.id]], option.isAllow ? .accepted : .declined)
        default:
            throw AgentError(.invalidInput, "要求に対応する種類の回答を指定してください。")
        }
    }

    private static func toolResult(_ output: Any) -> AgentContent {
        if let text = output as? String { return .text(text) }
        if let result = output as? [String: Any],
           let text = result["content"] as? String ?? result["message"] as? String {
            return .text(text)
        }
        return .code(AgentJSON.pretty(output))
    }
}

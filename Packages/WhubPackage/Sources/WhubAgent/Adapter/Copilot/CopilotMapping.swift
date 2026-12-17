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

    private static func toolResult(_ output: Any) -> AgentContent {
        if let text = output as? String { return .text(text) }
        if let result = output as? [String: Any],
           let text = result["content"] as? String ?? result["message"] as? String {
            return .text(text)
        }
        return .code(AgentJSON.pretty(output))
    }
}

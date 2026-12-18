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

    struct QuestionField {
        let id: String
        let isMultiSelect: Bool
        let values: [String: String]
    }

    enum ReplyContext {
        case approval
        case elicitation([QuestionField])
    }

    static func request(method: String, params: [String: Any],
                        rpcID: Any) -> (request: AgentRequest, reply: ReplyContext)? {
        switch method {
        case "session/request_permission":
            return approvalRequest(params: params, rpcID: rpcID).map { ($0, .approval) }
        case "elicitation/create":
            return elicitationRequest(params: params, rpcID: rpcID)
        default:
            return nil
        }
    }

    static func response(_ response: AgentResponse, for request: AgentRequest,
                         reply: ReplyContext) throws -> (result: [String: Any], outcome: AgentRequestOutcome) {
        switch (request.kind, reply, response) {
        case (.approval(let approval), .approval, .approvalOption(let optionID)):
            guard let option = approval.options.first(where: { $0.id == optionID }) else {
                throw AgentError(.invalidInput, "承認要求の選択肢から選んでください。")
            }
            return (["outcome": ["outcome": "selected", "optionId": option.id]], option.isAllow ? .accepted : .declined)
        case (.questions, .elicitation(let fields), .answers(let answers)):
            return (["action": "accept", "content": try elicitationContent(fields, answers: answers)], .answered)
        case (.questions, .elicitation, .declineQuestions):
            return (["action": "decline"], .declined)
        case (.questions, .elicitation, .cancelQuestions):
            return (["action": "cancel"], .cancelled)
        default:
            throw AgentError(.invalidInput, "要求に対応する種類の回答を指定してください。")
        }
    }

    private static func approvalRequest(params: [String: Any], rpcID: Any) -> AgentRequest? {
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

    private static func elicitationRequest(params: [String: Any],
                                           rpcID: Any) -> (request: AgentRequest, reply: ReplyContext)? {
        guard params["mode"] as? String == "form",
              let properties = (params["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any] else { return nil }
        let keys = properties.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var questions: [AgentQuestion] = []
        var fields: [QuestionField] = []
        for key in keys {
            guard let property = properties[key] as? [String: Any],
                  let prompt = property["title"] as? String, !prompt.isEmpty else { return nil }
            let isMultiSelect = property["type"] as? String == "array"
            let rawChoices = (isMultiSelect
                ? (property["items"] as? [String: Any])?["anyOf"]
                : property["oneOf"]) as? [[String: Any]] ?? []
            var options: [AgentQuestion.Option] = []
            var values: [String: String] = [:]
            for entry in rawChoices {
                guard let value = entry["const"] as? String, let label = entry["title"] as? String else { continue }
                options.append(.init(label: label, description: entry["description"] as? String ?? ""))
                if values[label] == nil { values[label] = value }
            }
            questions.append(AgentQuestion(id: key, prompt: prompt, options: options,
                                           isSecret: false, isMultiSelect: isMultiSelect))
            fields.append(.init(id: key, isMultiSelect: isMultiSelect, values: values))
        }
        guard !questions.isEmpty else { return nil }
        return (AgentRequest(id: "request:" + AgentJSON.pretty(rpcID), kind: .questions(questions), allowsDismiss: true),
                .elicitation(fields))
    }

    private static func elicitationContent(_ fields: [QuestionField],
                                           answers: [String: String]) throws -> [String: Any] {
        var content: [String: Any] = [:]
        for field in fields {
            let raw = (answers[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { throw AgentError(.invalidInput, "すべての質問に回答してください。") }
            if field.isMultiSelect {
                let labels = raw.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let selected = labels.compactMap { field.values[$0] }
                guard !selected.isEmpty, selected.count == labels.count else {
                    throw AgentError(.invalidInput, "質問の選択肢から選んでください。")
                }
                content[field.id] = selected
            } else if !field.values.isEmpty {
                guard let value = field.values[raw] else {
                    throw AgentError(.invalidInput, "質問の選択肢から選んでください。")
                }
                content[field.id] = value
            } else {
                content[field.id] = raw
            }
        }
        return content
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

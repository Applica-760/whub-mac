import Foundation

enum CopilotMapping {
    static func input(_ input: [AgentInput], skills: [AgentSkill] = [],
                       supportsImages: Bool = true) throws -> [[String: String]] {
        guard !input.isEmpty else { throw AgentError(.invalidInput, "入力が空です。") }
        var texts: [String] = []
        var images: [[String: String]] = []
        var selected: [AgentSkill] = []
        for part in input {
            switch part {
            case .text(let text): texts.append(text)
            case .image(let attachment):
                guard supportsImages else {
                    throw AgentError(.unsupported, "現在のCopilot接続では画像を送信できません。")
                }
                images.append([
                    "type": "image", "mimeType": attachment.mediaType,
                    "data": attachment.data.base64EncodedString(),
                ])
            case .skill(let skill):
                guard skills.contains(where: { $0.id == skill.id && $0.name == skill.name }) else {
                    throw AgentError(.invalidInput, "この接続で利用できるSkillを選び直してください。")
                }
                selected.append(skill)
            }
        }
        let text = try applyingSkill(selected, to: texts.joined(separator: "\n"))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else {
            throw AgentError(.invalidInput, "入力が空です。")
        }
        if trimmed.isEmpty { return images }
        return [["type": "text", "text": text]] + images
    }

    private static func applyingSkill(_ selected: [AgentSkill], to text: String) throws -> String {
        guard selected.count <= 1 else {
            throw AgentError(.invalidInput, "Copilotでは1回に1つのSkillだけ指定できます。")
        }
        guard let skill = selected.first else { return text }
        var body = text
        let mention = "(?<!\\S)[\\$/]" + NSRegularExpression.escapedPattern(for: skill.name) + "(?![\\p{L}\\p{N}_-])"
        if let range = body.range(of: mention, options: .regularExpression) { body.removeSubrange(range) }
        let rest = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? "/\(skill.name)" : "/\(skill.name) \(rest)"
    }

    static func skills(from update: [String: Any]) -> [AgentSkill]? {
        guard let commands = update["availableCommands"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return commands.compactMap { entry -> AgentSkill? in
            guard let name = entry["name"] as? String, !name.isEmpty, seen.insert(name).inserted else { return nil }
            return AgentSkill(id: name, name: name, description: entry["description"] as? String ?? "")
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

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

    private static func requestID(_ rpcID: Any) -> String { "request:" + AgentJSON.pretty(rpcID) }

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

    static func modelCatalog(
        _ configOptions: Any?
    ) -> (options: [AgentModelOption], selected: AgentModelOption?, effortConfigID: String?)? {
        guard let items = configOptions as? [[String: Any]],
              let modelConfig = items.first(where: {
                  $0["id"] as? String == "model" || $0["category"] as? String == "model"
              }),
              let modelEntries = modelConfig["options"] as? [[String: Any]] else { return nil }
        let currentModelID = modelConfig["currentValue"] as? String
        let effortConfig = items.first {
            $0["id"] as? String == "reasoning_effort" || $0["category"] as? String == "thought_level"
        }
        let effortConfigID = effortConfig?["id"] as? String
        let currentEffort = effortConfig?["currentValue"] as? String
        let efforts = (effortConfig?["options"] as? [[String: Any]] ?? []).compactMap {
            item -> (value: String, description: String)? in
            guard let value = item["value"] as? String, !value.isEmpty else { return nil }
            return (value, item["description"] as? String ?? "")
        }
        let defaultEffort = efforts.contains(where: { $0.value == currentEffort })
            ? currentEffort
            : efforts.first?.value
        var options: [AgentModelOption] = []
        for entry in modelEntries {
            guard let modelID = entry["value"] as? String, !modelID.isEmpty,
                  let displayName = entry["name"] as? String else { continue }
            let description = entry["description"] as? String ?? ""
            if modelID == currentModelID, !efforts.isEmpty {
                for item in efforts {
                    options.append(AgentModelOption(
                        id: "\(modelID):\(item.value)", modelID: modelID, displayName: displayName,
                        description: item.description.isEmpty ? description : item.description,
                        effort: item.value, isDefaultEffort: item.value == defaultEffort
                    ))
                }
            } else {
                options.append(AgentModelOption(
                    id: modelID, modelID: modelID, displayName: displayName,
                    description: description, effort: nil, isDefaultEffort: true
                ))
            }
        }
        return (options, selectedModelOption(from: items, in: options), effortConfigID)
    }

    static func selectedModelOption(from configOptions: Any?, in options: [AgentModelOption]) -> AgentModelOption? {
        guard let items = configOptions as? [[String: Any]],
              let modelID = items.first(where: {
                  $0["id"] as? String == "model" || $0["category"] as? String == "model"
              })?["currentValue"] as? String else { return nil }
        let effort = items.first(where: {
            $0["id"] as? String == "reasoning_effort" || $0["category"] as? String == "thought_level"
        })?["currentValue"] as? String
        return options.first { $0.modelID == modelID && $0.effort == effort }
    }

    static func usage(from update: [String: Any]) -> (used: Int, size: Int)? {
        guard let used = (update["used"] as? NSNumber)?.intValue,
              let size = (update["size"] as? NSNumber)?.intValue,
              used >= 0, size > 0 else { return nil }
        return (used, size)
    }

    static func statusText(usage: (used: Int, size: Int)?) -> String {
        guard let usage else { return "Context window:  Not reported" }
        let remaining = max(0, min(100, Int((1 - Double(usage.used) / Double(usage.size)) * 100)))
        let usedText = usage.used.formatted(.number)
        let sizeText = usage.size.formatted(.number)
        return "Context window:  \(remaining)% left (\(usedText) used / \(sizeText))"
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
        return AgentRequest(id: requestID(rpcID), kind: .approval(approval))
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
        return (AgentRequest(id: requestID(rpcID), kind: .questions(questions), allowsDismiss: true,
                             questionMessage: params["message"] as? String),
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

extension CopilotMapping {
    static func historyPage(_ result: [String: Any]) throws -> AgentHistoryPage {
        guard let sessions = result["sessions"] as? [[String: Any]] else {
            throw AgentError(.adapterFailed, "履歴一覧の形式が不正です。")
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        let entries = try sessions.map { item -> AgentHistoryEntry in
            guard let id = item["sessionId"] as? String, !id.isEmpty,
                  let cwd = item["cwd"] as? String, cwd.hasPrefix("/"),
                  let updatedAt = (item["updatedAt"] as? String).flatMap({
                      fractional.date(from: $0) ?? standard.date(from: $0)
                  }) else {
                throw AgentError(.adapterFailed, "履歴項目の形式が不正です。")
            }
            return AgentHistoryEntry(id: id, name: item["title"] as? String, preview: nil,
                                     directory: cwd, updatedAt: updatedAt)
        }
        return AgentHistoryPage(entries: entries, nextCursor: result["nextCursor"] as? String)
    }

    static func exchanges(_ updates: [[String: Any]], skills: [AgentSkill] = []) -> [AgentExchange] {
        var result: [AgentExchange] = []
        var current: (input: String, answer: String, toolUses: [AgentToolUse])?

        for update in updates {
            switch update["sessionUpdate"] as? String {
            case "user_message_chunk":
                guard let text = textContent(update), !text.isEmpty else { continue }
                if let item = current, !item.answer.isEmpty || !item.toolUses.isEmpty {
                    result.append(makeExchange(input: item.input, answer: item.answer, toolUses: item.toolUses, skills: skills))
                    current = nil
                }
                current = (input: (current?.input ?? "") + text,
                           answer: current?.answer ?? "",
                           toolUses: current?.toolUses ?? [])
            case "agent_message_chunk":
                guard current != nil, let text = textContent(update), !text.isEmpty else { continue }
                current?.answer += text
            case "tool_call", "tool_call_update":
                if var item = current {
                    applyToolUpdate(update, to: &item.toolUses)
                    current = item
                }
            default:
                break
            }
        }
        if let item = current {
            result.append(makeExchange(input: item.input, answer: item.answer, toolUses: item.toolUses, skills: skills))
        }
        return result
    }

    private static func applyToolUpdate(_ update: [String: Any], to toolUses: inout [AgentToolUse]) {
        guard let id = update["toolCallId"] as? String else { return }
        let existingIndex = toolUses.firstIndex { $0.id == id }
        guard let mapped = toolUse(id: id, update: update, previous: existingIndex.map { toolUses[$0] }) else { return }
        if let existingIndex { toolUses[existingIndex] = mapped }
        else { toolUses.append(mapped) }
    }

    private static func makeExchange(input: String, answer: String, toolUses: [AgentToolUse],
                                     skills: [AgentSkill]) -> AgentExchange {
        var exchange = AgentExchange(input: historyInput(from: input, skills: skills))
        exchange.status = .completed
        exchange.outputs = toolUses.map { .toolUse($0) }
        if !answer.isEmpty {
            exchange.outputs.append(.message(AgentMessage(
                id: UUID().uuidString, role: .answer, title: "回答",
                content: .markdown(answer), status: .completed
            )))
        }
        return exchange
    }

    private static func textContent(_ update: [String: Any]) -> String? {
        guard let content = update["content"] as? [String: Any],
              content["type"] as? String == "text" else { return nil }
        return content["text"] as? String
    }

    private static func historyInput(from text: String, skills: [AgentSkill]) -> [AgentInput] {
        if text.hasPrefix("/") {
            let body = text.dropFirst()
            let split = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
            let name = String(body[..<split])
            if let skill = skills.first(where: { $0.name == name }) {
                let rest = body[split...].trimmingCharacters(in: .whitespacesAndNewlines)
                return rest.isEmpty ? [.skill(skill)] : [.skill(skill), .text(rest)]
            }
        }
        return [.text(text)]
    }
}

import Foundation

enum AntigravityMapping {
    static func input(_ input: [AgentInput], skills: [AgentSkill] = []) throws -> [[String: String]] {
        guard !input.isEmpty else { throw AgentError(.invalidInput, "入力が空です。") }
        var texts: [String] = []
        var images: [[String: String]] = []
        var selected: [AgentSkill] = []
        for part in input {
            switch part {
            case .text(let text): texts.append(text)
            case .image(let attachment):
                images.append(["type": "image", "mimeType": attachment.mediaType, "data": attachment.data.base64EncodedString()])
            case .skill(let skill):
                guard skills.contains(where: { $0.id == skill.id && $0.name == skill.name }) else {
                    throw AgentError(.invalidInput, "この接続で利用できるSkillを選び直してください。")
                }
                selected.append(skill)
            }
        }
        let text = applyingSkills(selected, to: texts.joined(separator: "\n"))
        if text.isEmpty && !images.isEmpty { return images }
        return [["type": "text", "text": text]] + images
    }

    private static func applyingSkills(_ selected: [AgentSkill], to text: String) -> String {
        guard !selected.isEmpty else { return text }
        var body = text
        for skill in selected {
            let mention = "(?<!\\S)\\$" + NSRegularExpression.escapedPattern(for: skill.name) + "(?![\\p{L}\\p{N}_-])"
            if let range = body.range(of: mention, options: .regularExpression) { body.removeSubrange(range) }
        }
        let commands = selected.map { "/\($0.name)" }.joined(separator: " ")
        let rest = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? commands : "\(commands) \(rest)"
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

    enum ReplyContext {
        case approval(allowID: String?, rejectID: String?)
        case elicitation([Field])

        struct Field {
            let id: String
            let isMultiSelect: Bool
            let hasOther: Bool
            let values: [String: String]
        }
    }

    static func request(method: String, params: [String: Any], rpcID: Any) throws -> (request: AgentRequest, reply: ReplyContext) {
        switch method {
        case "session/request_permission":
            guard let toolCall = params["toolCall"] as? [String: Any] else {
                throw AgentError(.adapterFailed, "承認要求の形式が不正です。")
            }
            let options = params["options"] as? [[String: Any]] ?? []
            let optionID = { (kind: String) in options.first { $0["kind"] as? String == kind }?["optionId"] as? String }
            let approval = AgentApprovalRequest(
                reason: toolCall["title"] as? String,
                command: (toolCall["rawInput"] as? [String: Any])?["command"] as? String,
                directory: nil, changePreview: nil, permissionsDescription: nil,
                details: AgentJSON.pretty(params)
            )
            return (AgentRequest(id: requestID(rpcID), kind: .approval(approval)),
                    .approval(allowID: optionID("allow_once"), rejectID: optionID("reject_once")))
        case "elicitation/create":
            guard params["mode"] as? String == "form",
                  let properties = (params["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any] else {
                throw AgentError(.adapterFailed, "質問要求の形式が不正です。")
            }
            let keys = properties.keys
                .filter { !($0.hasSuffix("_other") && properties[String($0.dropLast(6))] != nil) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var questions: [AgentQuestion] = []
            var fields: [ReplyContext.Field] = []
            for key in keys {
                guard let property = properties[key] as? [String: Any],
                      let prompt = property["title"] as? String, !prompt.isEmpty else {
                    throw AgentError(.adapterFailed, "質問の形式が不正です。")
                }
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
                fields.append(.init(id: key, isMultiSelect: isMultiSelect,
                                    hasOther: properties[key + "_other"] is [String: Any], values: values))
            }
            guard !questions.isEmpty else { throw AgentError(.adapterFailed, "質問の形式が不正です。") }
            return (AgentRequest(id: requestID(rpcID), kind: .questions(questions),
                                 questionMessage: params["message"] as? String, allowsQuestionCancel: true),
                    .elicitation(fields))
        default:
            throw AgentError(.unsupported, "未対応の要求です: \(method)")
        }
    }

    static func response(_ response: AgentResponse,
                         reply: ReplyContext) throws -> (result: [String: Any], outcome: AgentRequestOutcome) {
        switch (reply, response) {
        case (.approval(let allowID, let rejectID), .approval(let allow)):
            guard let optionID = allow ? allowID : rejectID else {
                throw AgentError(.adapterFailed, "承認要求の選択肢を確認できませんでした。")
            }
            return (["outcome": ["outcome": "selected", "optionId": optionID]], allow ? .accepted : .declined)
        case (.elicitation(let fields), .answers(let answers)):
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
                } else if let value = field.values[raw] {
                    content[field.id] = value
                } else if field.hasOther {
                    content[field.id + "_other"] = raw
                } else {
                    throw AgentError(.invalidInput, "質問の選択肢から選んでください。")
                }
            }
            return (["action": "accept", "content": content], .answered)
        case (.elicitation, .cancelQuestions):
            return (["action": "cancel"], .cancelled)
        default:
            throw AgentError(.invalidInput, "要求に対応する種類の回答を指定してください。")
        }
    }

    static func textContent(_ update: [String: Any]) -> String? {
        guard let content = update["content"] as? [String: Any],
              content["type"] as? String == "text" else { return nil }
        return content["text"] as? String
    }

    static func historyPage(_ result: [String: Any]) throws -> AgentHistoryPage {
        guard let sessions = result["sessions"] as? [[String: Any]] else {
            throw AgentError(.adapterFailed, "履歴一覧の形式が不正です。")
        }
        let formatter = ISO8601DateFormatter()
        let entries = try sessions.map { item -> AgentHistoryEntry in
            guard let id = item["sessionId"] as? String, !id.isEmpty,
                  let cwd = item["cwd"] as? String, cwd.hasPrefix("/"),
                  let updatedAt = (item["updatedAt"] as? String).flatMap({ formatter.date(from: $0) }) else {
                throw AgentError(.adapterFailed, "履歴項目の形式が不正です。")
            }
            return AgentHistoryEntry(id: id, name: item["title"] as? String, preview: nil,
                                     directory: cwd, updatedAt: updatedAt)
        }
        return AgentHistoryPage(entries: entries, nextCursor: result["nextCursor"] as? String)
    }

    static func exchanges(_ updates: [[String: Any]]) -> [AgentExchange] {
        var result: [AgentExchange] = []
        var current: (input: String, answer: String, toolUses: [AgentToolUse])?

        func flush() {
            guard let item = current else { return }
            var exchange = AgentExchange(input: [.text(item.input)])
            exchange.status = .completed
            exchange.outputs = item.toolUses.map { .toolUse($0) }
            if !item.answer.isEmpty {
                exchange.outputs.append(.message(AgentMessage(
                    id: UUID().uuidString, role: .answer, title: "回答",
                    content: .markdown(item.answer), status: .completed
                )))
            }
            result.append(exchange)
            current = nil
        }

        for update in updates {
            switch update["sessionUpdate"] as? String {
            case "user_message_chunk":
                guard let text = textContent(update), !text.isEmpty else { continue }
                if let item = current, !item.answer.isEmpty || !item.toolUses.isEmpty { flush() }
                current = (input: (current?.input ?? "") + text,
                           answer: current?.answer ?? "",
                           toolUses: current?.toolUses ?? [])
            case "agent_message_chunk":
                guard current != nil, let text = textContent(update), !text.isEmpty else { continue }
                current?.answer += text
            case "tool_call", "tool_call_update":
                guard var item = current, let id = update["toolCallId"] as? String else { continue }
                let existingIndex = item.toolUses.firstIndex { $0.id == id }
                guard let mapped = toolUse(id: id, update: update, previous: existingIndex.map { item.toolUses[$0] }) else { continue }
                if let existingIndex { item.toolUses[existingIndex] = mapped }
                else { item.toolUses.append(mapped) }
                current = item
            default:
                break
            }
        }
        flush()
        return result
    }

    static func modelCatalog(_ result: [String: Any]) -> (options: [AgentModelOption], selected: AgentModelOption?)? {
        guard let configOptions = result["configOptions"] as? [[String: Any]],
              let modelConfig = configOptions.first(where: { $0["id"] as? String == "model" }),
              let modelEntries = modelConfig["options"] as? [[String: Any]] else { return nil }
        let baseModelIDs = Set(modelEntries.compactMap { $0["value"] as? String })
        let available = (result["models"] as? [String: Any])?["availableModels"] as? [[String: Any]] ?? []
        var options: [AgentModelOption] = []
        for entry in modelEntries {
            guard let modelID = entry["value"] as? String, !modelID.isEmpty,
                  let displayName = entry["name"] as? String else { continue }
            let description = entry["description"] as? String ?? ""
            let prefix = modelID + "-"
            let efforts = available.compactMap { item -> (id: String, effort: String)? in
                guard let id = item["modelId"] as? String, !baseModelIDs.contains(id), id.hasPrefix(prefix) else { return nil }
                let effort = String(id.dropFirst(prefix.count))
                return effort.isEmpty ? nil : (id, effort)
            }
            if efforts.isEmpty {
                options.append(AgentModelOption(id: modelID, modelID: modelID, displayName: displayName,
                                                description: description, effort: nil, isDefaultEffort: true))
            } else {
                for (index, item) in efforts.enumerated() {
                    options.append(AgentModelOption(id: item.id, modelID: modelID, displayName: displayName,
                                                    description: description, effort: item.effort,
                                                    isDefaultEffort: index == 0))
                }
            }
        }
        return (options, selectedModelOption(from: configOptions, in: options))
    }

    static func selectedModelOption(from configOptions: Any?, in options: [AgentModelOption]) -> AgentModelOption? {
        guard let items = configOptions as? [[String: Any]],
              let modelID = items.first(where: { $0["id"] as? String == "model" })?["currentValue"] as? String else {
            return nil
        }
        let effort = items.first(where: { $0["id"] as? String == "thought_level" })?["currentValue"] as? String
        return options.first { $0.modelID == modelID && $0.effort == effort }
    }

    static func skills(from update: [String: Any]) -> [AgentSkill]? {
        guard let commands = update["availableCommands"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return commands.compactMap { entry -> AgentSkill? in
            guard let name = entry["name"] as? String, !name.isEmpty, seen.insert(name).inserted else { return nil }
            return AgentSkill(id: name, name: name, description: entry["description"] as? String ?? "")
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
}

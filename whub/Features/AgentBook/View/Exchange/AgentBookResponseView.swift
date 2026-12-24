import AppKit
import Combine
import SwiftUI
import WhubAgent

struct AgentBookResponseView: View {
    struct Action: Equatable, Identifiable {
        let id: String
        let title: String
        let response: AgentResponse
        let isPrimary: Bool
        let isDestructive: Bool
    }

    static func approvalActions(for request: AgentRequest) -> [Action] {
        guard case .approval(let approval) = request.kind else { return [] }
        if approval.options.isEmpty {
            return [
                Action(id: "reject", title: "拒否", response: .approval(allow: false), isPrimary: false, isDestructive: true),
                Action(id: "allow", title: "承認", response: .approval(allow: true), isPrimary: true, isDestructive: false),
            ]
        }
        let primaryID = approval.options.first(where: \.isAllow)?.id
        return approval.options.map { option in
            Action(id: option.id, title: option.label, response: .approvalOption(id: option.id),
                   isPrimary: option.id == primaryID, isDestructive: !option.isAllow)
        }
    }

    static func questionDismissActions(for request: AgentRequest) -> [Action] {
        guard case .questions = request.kind, request.allowsDismiss || request.allowsQuestionCancel == true else { return [] }
        let cancel = Action(id: "cancel", title: "キャンセル", response: .cancelQuestions, isPrimary: false, isDestructive: false)
        guard request.allowsDismiss else { return [cancel] }
        return [cancel, Action(id: "decline", title: "辞退", response: .declineQuestions, isPrimary: false, isDestructive: true)]
    }

    static let cardWidth: CGFloat = 420

    let request: AgentRequest
    var detailsExpanded = false
    var toggleDetails: () -> Void = {}
    var isActive = true
    var isResponding = false
    var showsShortcutHints = true
    var headerIcon: AnyView? = nil
    var headerTrailing: AnyView? = nil
    var externalAnswers: Binding<[String: String]>? = nil
    let respond: (AgentResponse) -> Void
    @State private var localAnswers: [String: String] = [:]

    private var answers: [String: String] {
        externalAnswers?.wrappedValue ?? localAnswers
    }

    private func setAnswer(_ value: String, for questionID: String) {
        if let externalAnswers {
            var updated = externalAnswers.wrappedValue
            updated[questionID] = value
            externalAnswers.wrappedValue = updated
        } else {
            localAnswers[questionID] = value
        }
    }

    private var questions: [AgentQuestion] {
        if case .questions(let questions) = request.kind { return questions }
        return []
    }

    private var approval: AgentApprovalRequest? {
        if case .approval(let approval) = request.kind { return approval }
        return nil
    }

    private var headerTitle: String {
        if !request.isApproval { return "回答が必要です" }
        return request.outcome == nil ? "承認リクエスト" : "実行リクエスト"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let headerIcon {
                    headerIcon
                } else {
                    Image(systemName: "hand.raised")
                        .font(.headline)
                }
                Text(headerTitle)
                    .font(.headline)
                if let headerTrailing {
                    Spacer(minLength: 8)
                    headerTrailing
                }
            }
            if !request.isApproval {
                ViewThatFits(in: .vertical) {
                    questionFields().fixedSize(horizontal: false, vertical: true)
                    ScrollView { questionFields() }
                }
            } else {
                ViewThatFits(in: .vertical) {
                    approvalDetails().fixedSize(horizontal: false, vertical: true)
                    ScrollView { approvalDetails() }
                }
                if let outcome = request.outcome {
                    Text(outcome.agentBookText).font(.callout).foregroundStyle(.secondary)
                } else {
                    approvalButtons()
                        .disabled(!isActive || isResponding)
                }
            }
        }
        .disabled(isResponding)
        .frame(maxWidth: Self.cardWidth, alignment: .leading)
    }

    private func approvalButtons() -> some View {
        let actions = Self.approvalActions(for: request)
        let cancelID = actions.first(where: \.isDestructive)?.id
        return HStack(spacing: 10) {
            ForEach(actions) { action in
                if action.isPrimary {
                    Button { respond(action.response) } label: {
                        shortcutButtonLabel(action.title, shortcut: showsShortcutHints ? "⇧⌘↩" : nil, isProminent: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    let shortcut = showsShortcutHints && action.id == cancelID ? "⇧⌘⌫" : nil
                    Button(role: action.isDestructive ? .destructive : nil) { respond(action.response) } label: {
                        shortcutButtonLabel(action.title, shortcut: shortcut, isProminent: false)
                    }
                    .controlSize(.large)
                }
            }
        }
    }

    private func shortcutButtonLabel(_ title: String, shortcut: String?, isProminent: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.body.weight(.medium))
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 13, weight: .light, design: .monospaced))
                    .opacity(isProminent ? 0.68 : 0.45)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    private func questionFields() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = request.questionMessage, !message.isEmpty {
                Text(message)
                    .textSelection(.enabled)
            }
            ForEach(questions.indices, id: \.self) { index in
                let question = questions[index]
                let id = question.id
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(question.prompt)
                        if !question.options.isEmpty {
                            Text(question.isMultiSelect ? "複数選択" : "単一選択").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(question.options.indices, id: \.self) { optionIndex in
                        let option = question.options[optionIndex]
                        let selected = (answers[id] ?? "").components(separatedBy: ", ").contains(option.label)
                        Button(option.label) {
                            setAnswer(question.isMultiSelect ? toggle(option.label, in: answers[id] ?? "") : option.label, for: id)
                        }
                        .buttonStyle(AgentBookOptionButtonStyle(isSelected: selected))
                        .help(option.description)
                    }
                    let binding = Binding(get: { answers[id] ?? "" }, set: { setAnswer($0, for: id) })
                    Group {
                        if question.isSecret {
                            SecureField("回答", text: binding)
                        } else {
                            TextField("回答を入力", text: binding)
                        }
                    }
                    .textFieldStyle(.plain)
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
                }
            }
            questionActions()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func questionActions() -> some View {
        HStack(spacing: 10) {
            ForEach(Self.questionDismissActions(for: request)) { action in
                Button(action.title, role: action.isDestructive ? .destructive : nil) { respond(action.response) }
                    .controlSize(.large)
            }
            Button {
                respond(.answers(answers))
            } label: {
                shortcutButtonLabel("回答を送信", shortcut: showsShortcutHints ? "⇧⌘↩" : nil, isProminent: true)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!request.canSubmitQuestions(answers: answers))
        }
    }

    private func toggle(_ label: String, in answer: String) -> String {
        var labels = answer.components(separatedBy: ", ").filter { !$0.isEmpty }
        if let index = labels.firstIndex(of: label) { labels.remove(at: index) } else { labels.append(label) }
        return labels.joined(separator: ", ")
    }

    private func approvalDetails() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reason = approval?.reason, !reason.isEmpty { Text(reason) }
            if let command = approval?.command, !command.isEmpty {
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.leading, 12)
            }
            if let cwd = approval?.directory {
                Text(cwd)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            }
            if let preview = approval?.changePreview {
                ScrollView {
                    Text(preview).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                }.frame(maxHeight: 120)
            }
            if let permissions = approval?.permissionsDescription {
                Text(permissions).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
            DisclosureGroup("詳細", isExpanded: Binding(get: { detailsExpanded }, set: { _ in toggleDetails() })) {
                Text(approval?.details ?? "").font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

private struct AgentBookOptionButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        AgentBookOptionButton(configuration: configuration, isSelected: isSelected)
    }

    private struct AgentBookOptionButton: View {
        let configuration: Configuration
        let isSelected: Bool
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? AnyShapeStyle(.tint.opacity(configuration.isPressed ? 0.25 : 0.15))
                            : AnyShapeStyle(configuration.isPressed || isHovered ? .quaternary : .quinary), in: shape)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

struct AgentBookRequestEntryView: View {
    let request: AgentRequest?
    let pageSize: CGSize
    let contentBottom: CGFloat
    let scale: CGFloat
    var isActive = true
    var sessionActivity: RetainedPageActivity? = nil
    var featureActivity: RetainedPageActivity? = nil
    var isResponding = false
    var answers: Binding<[String: String]>? = nil
    let respond: (AgentRequest, AgentResponse) -> Void
    @State private var showsDetails = false

    private var canRespond: Bool {
        !isResponding && isActive && sessionActivity?.isActive.value != false && featureActivity?.isActive.value != false
    }

    private func respond(_ request: AgentRequest, with response: AgentResponse) {
        guard canRespond else { return }
        respond(request, response)
    }

    var body: some View {
        let anchorY = min(contentBottom, pageSize.height - 16)
        let above = anchorY > pageSize.height / 2
        let availableHeight = (above ? anchorY : pageSize.height - anchorY) * scale - 24
        Group {
            if let request {
                AgentBookResponseView(request: request, detailsExpanded: showsDetails,
                    toggleDetails: { showsDetails.toggle() },
                    isActive: canRespond, isResponding: isResponding,
                    externalAnswers: answers) { respond(request, with: $0) }
                    .padding(14)
                    .modifier(AgentBookRequestSurface())
                    .frame(width: max(1, min(AgentBookResponseView.cardWidth, (pageSize.width - 32) * scale)))
                    .frame(maxHeight: max(1, availableHeight))
                    .padding(.top, above ? 0 : anchorY + 12)
                    .padding(.bottom, above ? pageSize.height - anchorY + 12 : 0)
            }
        }
        .frame(width: pageSize.width, height: pageSize.height, alignment: above ? .bottom : .top)
        .opacity(isActive ? 1 : 0)
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
        .onChange(of: request?.id) { _, _ in showsDetails = false }
    }
}

import Combine
import Foundation
import WhubAgent

struct AgentBookPendingRequest: Equatable, Identifiable {
    let tabID: AgentBookTabStore.ID
    let tabIndex: Int
    let agentKind: AgentKind
    let purpose: AgentBookTabPurpose?
    let request: AgentRequest

    var id: String { "\(tabID.uuidString):\(request.id)" }
}

struct AgentBookRequestQueue: Equatable {
    private var arrivalOrder: [String] = []
    private var latestByKey: [String: AgentBookPendingRequest] = [:]
    private var questionAnswersByRequest: [String: [String: String]] = [:]

    @discardableResult
    mutating func sync(tabs: [AgentBookTabStore], overrides: [AgentBookTabStore.ID: [AgentExchange]] = [:]) -> Bool {
        let previous = self
        var nextByKey: [String: AgentBookPendingRequest] = [:]
        var orderedCurrentKeys: [String] = []
        var currentRequestIDs = Set<String>()
        for (index, tab) in tabs.enumerated() {
            for request in Self.pendingRequests(in: tab, exchanges: overrides[tab.id]) {
                let item = AgentBookPendingRequest(
                    tabID: tab.id,
                    tabIndex: index + 1,
                    agentKind: tab.store.agentKind,
                    purpose: tab.purpose,
                    request: request
                )
                nextByKey[item.id] = item
                orderedCurrentKeys.append(item.id)
                currentRequestIDs.insert(request.id)
            }
        }
        let currentKeys = Set(orderedCurrentKeys)
        arrivalOrder.removeAll { !currentKeys.contains($0) }
        for key in orderedCurrentKeys where !arrivalOrder.contains(key) {
            arrivalOrder.append(key)
        }
        latestByKey = nextByKey
        questionAnswersByRequest = questionAnswersByRequest.filter { currentRequestIDs.contains($0.key) }
        return self != previous
    }

    func orderedRequests(tabs: [AgentBookTabStore], selectedTabID: AgentBookTabStore.ID) -> [AgentBookPendingRequest] {
        let indexByTabID = Dictionary(uniqueKeysWithValues: tabs.enumerated().map { ($0.element.id, $0.offset + 1) })
        let tabByID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let ordered = arrivalOrder.compactMap { key -> AgentBookPendingRequest? in
            guard let cached = latestByKey[key],
                  let tab = tabByID[cached.tabID],
                  let tabIndex = indexByTabID[cached.tabID] else { return nil }
            return AgentBookPendingRequest(
                tabID: cached.tabID,
                tabIndex: tabIndex,
                agentKind: tab.store.agentKind,
                purpose: tab.purpose,
                request: cached.request
            )
        }
        let selected = ordered.filter { $0.tabID == selectedTabID }
        let others = ordered.filter { $0.tabID != selectedTabID }
        return selected + others
    }

    func answers(for requestID: String) -> [String: String] {
        questionAnswersByRequest[requestID] ?? [:]
    }

    mutating func setAnswers(_ answers: [String: String], for requestID: String) {
        questionAnswersByRequest[requestID] = answers
    }

    mutating func setAnswer(_ value: String, for questionID: String, requestID: String) {
        var current = questionAnswersByRequest[requestID] ?? [:]
        current[questionID] = value
        questionAnswersByRequest[requestID] = current
    }

    private static func pendingRequests(in tab: AgentBookTabStore, exchanges: [AgentExchange]? = nil) -> [AgentRequest] {
        guard !tab.store.isClosed else { return [] }
        let source = exchanges ?? tab.store.exchanges
        return source.last(where: { $0.status == .running })?.pendingRequests ?? []
    }
}

extension AgentBookStore {
    var pendingRequests: [AgentBookPendingRequest] {
        requestQueue.orderedRequests(tabs: tabs, selectedTabID: selectedTabID)
    }

    var activePendingRequest: AgentBookPendingRequest? {
        pendingRequests.first
    }

    var canSubmitActiveRequest: Bool {
        activeResponseTarget(using: submissionResponse) != nil
    }

    var canRejectActiveApproval: Bool {
        activeResponseTarget(using: rejectionResponse) != nil
    }

    func questionAnswers(for requestID: String) -> [String: String] {
        requestQueue.answers(for: requestID)
    }

    func setQuestionAnswers(_ answers: [String: String], for requestID: String) {
        objectWillChange.send()
        requestQueue.setAnswers(answers, for: requestID)
    }

    func setQuestionAnswer(_ value: String, for questionID: String, requestID: String) {
        objectWillChange.send()
        requestQueue.setAnswer(value, for: questionID, requestID: requestID)
    }

    @discardableResult
    func submitActiveRequest() async -> Bool {
        await respondToActive(using: submissionResponse)
    }

    @discardableResult
    func rejectActiveApproval() async -> Bool {
        await respondToActive(using: rejectionResponse)
    }

    func respond(to pending: AgentBookPendingRequest, with response: AgentResponse) async {
        guard let tab = tabs.first(where: { $0.id == pending.tabID }),
              canRespond(pending.request, in: tab) else { return }
        await tab.store.respond(to: pending.request.id, with: response)
    }

    func isResponding(to pending: AgentBookPendingRequest) -> Bool {
        tabs.first(where: { $0.id == pending.tabID })?.store.respondingRequestIDs.contains(pending.request.id) ?? false
    }

    @discardableResult
    func syncPendingRequests(updating tabID: AgentBookTabStore.ID? = nil, exchanges: [AgentExchange]? = nil) -> Bool {
        var next = requestQueue
        let changed: Bool
        if let tabID, let exchanges {
            changed = next.sync(tabs: tabs, overrides: [tabID: exchanges])
        } else {
            changed = next.sync(tabs: tabs)
        }
        guard changed else { return false }
        objectWillChange.send()
        requestQueue = next
        return true
    }

    private func respondToActive(using makeResponse: (AgentBookPendingRequest) -> AgentResponse?) async -> Bool {
        guard let target = activeResponseTarget(using: makeResponse) else { return false }
        await respond(to: target.pending, with: target.response)
        return true
    }

    private func activeResponseTarget(
        using makeResponse: (AgentBookPendingRequest) -> AgentResponse?
    ) -> (pending: AgentBookPendingRequest, response: AgentResponse)? {
        guard let pending = activePendingRequest,
              let tab = tabs.first(where: { $0.id == pending.tabID }),
              canRespond(pending.request, in: tab),
              let response = makeResponse(pending) else { return nil }
        return (pending, response)
    }

    private func submissionResponse(for pending: AgentBookPendingRequest) -> AgentResponse? {
        if pending.request.isApproval {
            return pending.request.approvalResponse(allow: true)
        }
        let answers = requestQueue.answers(for: pending.request.id)
        guard pending.request.canSubmitQuestions(answers: answers) else { return nil }
        return .answers(answers)
    }

    private func rejectionResponse(for pending: AgentBookPendingRequest) -> AgentResponse? {
        guard pending.request.isApproval else { return nil }
        return pending.request.approvalResponse(allow: false)
    }

    private func canRespond(_ request: AgentRequest, in tab: AgentBookTabStore) -> Bool {
        tab.store.isConnected && !tab.store.respondingRequestIDs.contains(request.id)
    }
}

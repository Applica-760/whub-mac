import Combine
import Foundation
import WhubAgent

struct AgentBookPendingRequest: Equatable, Identifiable {
    let tabID: AgentBookTabStore.ID
    let tabIndex: Int
    let agentKind: AgentKind
    let purpose: AgentBookTabPurpose?
    let directory: String?
    let request: AgentRequest

    var id: String { "\(tabID.uuidString):\(request.id)" }
}

struct AgentBookRequestQueue {
    private var arrivalOrder: [String] = []
    private var questionAnswersByRequest: [String: [String: String]] = [:]

    mutating func sync(tabs: [AgentBookTabStore], overrides: [AgentBookTabStore.ID: [AgentExchange]] = [:]) {
        let requestsByTab: [(AgentBookTabStore.ID, [AgentRequest])] = tabs.map { tab in
            (tab.id, Self.pendingRequests(in: tab, exchanges: overrides[tab.id]))
        }
        let currentKeys = Set(requestsByTab.flatMap { tabID, requests in
            requests.map { Self.key(tabID: tabID, requestID: $0.id) }
        })
        let currentRequestIDs = Set(requestsByTab.flatMap { _, requests in
            requests.map(\.id)
        })
        arrivalOrder.removeAll { !currentKeys.contains($0) }
        for (tabID, requests) in requestsByTab {
            for request in requests {
                let key = Self.key(tabID: tabID, requestID: request.id)
                if !arrivalOrder.contains(key) {
                    arrivalOrder.append(key)
                }
            }
        }
        questionAnswersByRequest = questionAnswersByRequest.filter { currentRequestIDs.contains($0.key) }
    }

    func orderedRequests(tabs: [AgentBookTabStore], selectedTabID: AgentBookTabStore.ID) -> [AgentBookPendingRequest] {
        var itemsByKey: [String: AgentBookPendingRequest] = [:]
        for (index, tab) in tabs.enumerated() {
            for request in Self.pendingRequests(in: tab) {
                let item = AgentBookPendingRequest(
                    tabID: tab.id,
                    tabIndex: index + 1,
                    agentKind: tab.store.agentKind,
                    purpose: tab.purpose,
                    directory: tab.store.directory,
                    request: request
                )
                itemsByKey[item.id] = item
            }
        }
        let ordered = arrivalOrder.compactMap { itemsByKey[$0] }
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

    private static func key(tabID: AgentBookTabStore.ID, requestID: String) -> String {
        "\(tabID.uuidString):\(requestID)"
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

    func syncPendingRequests(updating tabID: AgentBookTabStore.ID? = nil, exchanges: [AgentExchange]? = nil) {
        if let tabID, let exchanges {
            requestQueue.sync(tabs: tabs, overrides: [tabID: exchanges])
        } else {
            requestQueue.sync(tabs: tabs)
        }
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
            return AgentBookResponseView.approvalResponse(for: pending.request, allow: true)
        }
        let answers = requestQueue.answers(for: pending.request.id)
        guard AgentBookResponseView.canSubmitQuestions(for: pending.request, answers: answers) else { return nil }
        return .answers(answers)
    }

    private func rejectionResponse(for pending: AgentBookPendingRequest) -> AgentResponse? {
        guard pending.request.isApproval else { return nil }
        return AgentBookResponseView.approvalResponse(for: pending.request, allow: false)
    }

    private func canRespond(_ request: AgentRequest, in tab: AgentBookTabStore) -> Bool {
        tab.store.isConnected && !tab.store.respondingRequestIDs.contains(request.id)
    }
}

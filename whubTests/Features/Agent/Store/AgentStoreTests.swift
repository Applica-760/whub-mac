import AppKit
import Combine
import Foundation
import SwiftData
import SwiftUI
import Synchronization
import Testing
import WhubClient
import WhubCore
@testable import WhubAgent
@testable import whub

@Suite @MainActor
struct AgentStoreTests {
    @Test func additionalInputsPreserveTypedContentAndOutputPosition() async throws {
        let backend = TestAgentSession()
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text(" first ")])
        backend.emit(.output(.message(WhubAgent.AgentMessage(id: "p", role: .progress, title: "Progress", content: .text("working"), status: .running))))
        #expect(await testEventually { store.exchanges.first?.outputs.count == 1 })
        let skill = AgentSkill(id: "/review", name: "review", description: "")
        let input: [whub.AgentInput] = [.text(" more "), .image(whub.AgentImageAttachment(image: try testImage())), .skill(skill)]
        #expect(await store.sendAdditionalInput(input))
        let additional = try #require(store.exchanges.first?.additionalInputs.first)
        #expect(additional.outputIndex == 1)
        #expect(additional.input[0] == .text("more"))
        #expect(try AgentModelMapping().input(additional.input) == backend.additional.first)
        #expect(store.exchanges.count == 1 && backend.sent == [[.text("first")]])
    }

    @Test(arguments: [false, true])
    func failedOrCompletedSteeringDoesNotAppendInput(completesDuringRequest: Bool) async {
        let backend = TestAgentSession()
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text("first")])
        backend.additionalAction = { _ in
            if completesDuringRequest {
                backend.emit(.completed)
                #expect(await testEventually { !store.isBusy })
            }
            throw CodexAgentError(message: "rejected")
        }
        store.draft = [.text("new edits")]
        #expect(await store.sendAdditionalInput([.text("more")]) == false)
        #expect(store.exchanges.first?.additionalInputs.isEmpty == true)
        #expect(store.draft == [.text("new edits")])
        if completesDuringRequest { #expect(store.exchanges.first?.status == .completed) }
    }

    @Test func concurrentSteeringAndStoppingAreBlocked() async {
        let backend = TestAgentSession()
        var reply: CheckedContinuation<Void, Never>?
        backend.additionalAction = { _ in await withCheckedContinuation { reply = $0 } }
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text("first")])
        let sending = Task { await store.sendAdditionalInput([.text("more")]) }
        #expect(await testEventually { reply != nil })
        #expect(await store.sendAdditionalInput([.text("duplicate")]) == false)
        #expect(backend.additional.count == 1)
        reply?.resume()
        #expect(await sending.value)
        await store.interrupt()
        #expect(store.isStopping && backend.interrupts == 1)
        #expect(await store.sendAdditionalInput([.text("late")]) == false)
    }

    @Test func outputsReplaceByIDAndRequestsResolveIndependently() async throws {
        let backend = TestAgentSession()
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text("first")])
        let first = AgentRequest(id: "one", kind: .approval(AgentApprovalRequest(reason: nil, command: "ls", directory: nil, changePreview: nil, permissionsDescription: nil, details: nil)))
        let second = AgentRequest(id: "two", kind: .questions([AgentQuestion(id: "q", prompt: "Which?", options: [], isSecret: false)]))
        backend.emit(.output(.request(first)))
        backend.emit(.output(.request(second)))
        #expect(await testEventually { store.exchanges.first?.pendingRequests.count == 2 })
        await store.respond(to: "two", with: .answers([:]))
        #expect(backend.responses.isEmpty)
        var releaseResponse: CheckedContinuation<Void, Never>?
        backend.respondAction = { id, _ in
            if id == "one" {
                await withCheckedContinuation { releaseResponse = $0 }
            }
            var resolved = id == "one" ? first : second
            resolved.outcome = id == "one" ? .accepted : .answered
            backend.emit(.output(.request(resolved)))
        }
        let responding = Task { await store.respond(to: "one", with: .approval(allow: true)) }
        defer { releaseResponse?.resume(); responding.cancel() }
        try #require(await testEventually { releaseResponse != nil && store.respondingRequestIDs.contains("one") })

        await store.respond(to: "one", with: .approval(allow: false))
        #expect(backend.responses == ["one"])
        releaseResponse?.resume()
        releaseResponse = nil
        await responding.value
        try #require(await testEventually {
            store.respondingRequestIDs.isEmpty && store.exchanges.first?.pendingRequests.map(\.id) == ["two"]
        })
        #expect(store.exchanges.first?.outputs.count == 2)
        await store.respond(to: "one", with: .approval(allow: false))
        #expect(backend.responses == ["one"])
        await store.respond(to: "two", with: .answers(["q": "answer"]))
        #expect(backend.responses == ["one", "two"])
        #expect(await testEventually { store.exchanges.first?.pendingRequests.isEmpty == true })
    }

    @Test func interruptionRestoresSubmittedInputButKeepsNewDraft() async {
        for hasNewDraft in [false, true] {
            let backend = TestAgentSession()
            let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
            await store.connect(directory: "/project")
            await store.send([.text("submitted")])
            if hasNewDraft { store.draft = [.text("new draft")] }
            backend.emit(.interrupted)
            #expect(await testEventually { !store.isBusy })
            #expect(store.exchanges.first?.status == .interrupted)
            #expect(store.draft == [.text(hasNewDraft ? "new draft" : "submitted")])
            store.disconnect()
        }
    }

    @Test(arguments: [WhubAgent.AgentExecutionStatus.running, .completed, .interrupted])
    func streamEndingFailsActiveWorkAndPreservesFinishedWork(status: WhubAgent.AgentExecutionStatus) async throws {
        let backend = TestAgentSession()
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.send([.text("submitted")])
        if status == .completed { backend.emit(.completed) }
        if status == .interrupted { backend.emit(.interrupted) }
        try #require(await testEventually { store.exchanges.first?.status == status })

        backend.finish()

        try #require(await testEventually { store.isClosed })
        #expect(!store.isBusy && !store.isConnected)
        #expect(store.exchanges.first?.status == (status == .running ? .failed : status))
        #expect(store.draft == (status == .completed ? [] : [.text("submitted")]))
    }

    @Test func explicitSessionCloseInterruptsActiveWork() async throws {
        let backend = TestAgentSession()
        let session = AgentSession(directory: "/project", adapter: backend)
        defer { session.close() }
        _ = try session.execute(AgentCommand(action: .send([.text("submitted")])))
        try #require(await testEventually { session.state.commands.first?.status == .completed })

        session.close()

        #expect(session.state.isClosed && backend.isClosed)
        #expect(session.state.exchanges.first?.status == .interrupted)
    }

    @Test func resumeUsesOriginalDirectoryAndRejectsRunningSnapshot() async {
        for invalid in [false, true] {
            let backend = TestAgentSession()
            backend.resumeAction = { entry in
                var exchange = WhubAgent.AgentExchange(input: [.text("Question")])
                exchange.status = .completed
                if invalid { exchange.status = .running }
                return AgentHistorySnapshot(entry: entry, exchanges: [exchange], selectedModelOption: nil)
            }
            let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
            let entry = testHistoryEntry(directory: "/original")
            #expect(await store.resume(entry) == !invalid)
            #expect(backend.directories == ["/original"])
            #expect(store.exchanges.count == (invalid ? 0 : 1))
            #expect(store.isClosed == invalid)
            if !invalid { #expect(store.conversationID == entry.id) }
            store.disconnect()
        }
    }

    @Test func storeKeepsSelectionAndDraftWhenModelUpdateFails() async {
        let backend = TestAgentSession()
        let old = AgentModelOption(id: "old", modelID: "old-model", displayName: "Old", description: "", effort: "medium", isDefaultEffort: true)
        let next = AgentModelOption(id: "new", modelID: "new-model", displayName: "New", description: "", effort: "high", isDefaultEffort: true)
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        backend.emit(.modelOptionChanged(old))
        #expect(await testEventually { store.selectedModelOption?.id == "old" })
        store.draft = [.text("unfinished prompt")]
        backend.changeModelAction = { _ in throw AgentError(.unsupported, "unsupported") }
        await store.changeModel(next)
        #expect(store.selectedModelOption?.id == "old")
        #expect(store.draft == [.text("unfinished prompt")])
        #expect(store.errorMessage == "unsupported")
        #expect(!store.isChangingModel)
    }

    @Test func storeBlocksConcurrentModelChangesAndIgnoresLateResponse() async throws {
        let backend = TestAgentSession()
        var reply: CheckedContinuation<Void, Never>?
        backend.changeModelAction = { _ in await withCheckedContinuation { reply = $0 } }
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        await store.connect(directory: "/project")
        let option = AgentModelOption(id: "new", modelID: "new", displayName: "New", description: "", effort: "high", isDefaultEffort: true)
        let changing = Task { await store.changeModel(option) }
        defer {
            store.disconnect()
            reply?.resume()
        }
        try #require(await testEventually { reply != nil && store.isChangingModel })
        #expect(!store.canSend)
        await store.changeModel(option)
        #expect(backend.changedOptions.count == 1)
        store.disconnect()
        backend.emit(.modelOptionChanged(option))
        reply?.resume()
        reply = nil
        await changing.value
        #expect(store.selectedModelOption == nil)
    }

    @Test func failedSendKeepsDraftAndClearsBusyState() async throws {
        let backend = TestAgentSession()
        backend.sendAction = { _ in throw AgentError(.invalidInput, "unsupported") }
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        let image = whub.AgentImageAttachment(image: try testImage())
        store.draft = [.text("describe"), .image(image)]
        await store.send(store.draft)
        #expect(store.draft == [.text("describe"), .image(image)])
        #expect(!store.isBusy && store.errorMessage == "unsupported")
    }

    @Test func commandResultsUseCommonStructuredContent() async throws {
        let store = AgentStore(kind: .codex, target: testAgentTarget(TestAgentSession()))
        defer { store.disconnect() }
        await store.interrupt(recordResult: true)
        let output = try #require(store.exchanges.last?.answers.first)
        guard case .slashCommandResult(let result) = output else {
            Issue.record("Expected structured command result"); return
        }
        #expect(result.command == .stop)
        #expect(result.content == [.text("実行中の作業はありません。")])
        let source = "value\n```\ninjected\n````"
        let markdown = whub.AgentContent.code(source).agentBookMarkdown
        #expect(markdown.hasPrefix("`````\n") && markdown.hasSuffix("\n`````"))
        let document = MarkdownBlockRenderer(document: MarkdownDocument(source: markdown), width: 600, colorScheme: .dark)
        #expect(document.codes.map(\.text).joined().trimmingCharacters(in: .newlines) == source)
    }

    @Test func loadStatusRecordsCommandResultAndClearsLoadingState() async throws {
        let backend = TestAgentSession()
        backend.status = [.code("Status: ready")]
        let store = AgentStore(kind: .codex, target: testAgentTarget(backend))
        defer { store.disconnect() }
        await store.connect(directory: "/project")
        await store.loadStatus(recordResult: true)
        let output = try #require(store.exchanges.last?.answers.first)
        guard case .slashCommandResult(let result) = output else { Issue.record("Missing status result"); return }
        #expect(result.command == .status && result.content == store.statusContent)
        #expect(store.statusContent.map(\.agentBookText) == ["Status: ready"])
        #expect(!store.isLoadingStatus)
    }
}

@MainActor
@Test func remoteChangeRequestRetriesTimeoutTwice() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AgentChangeTimeoutProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let api = try WhubClient(baseURL: #require(URL(string: "http://localhost")), session: session).agent
    do {
        _ = try await api.changes(sessionID: UUID(), snapshotID: UUID(), after: 0)
        Issue.record("Expected the final timeout to propagate")
    } catch let error as URLError {
        #expect(error.code == .timedOut)
    }
    #expect(AgentChangeTimeoutProtocol.attempts.withLock { $0 } == 3)
}

private final class AgentChangeTimeoutProtocol: URLProtocol, @unchecked Sendable {
    static let attempts = Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.attempts.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
    }

    override func stopLoading() {}
}

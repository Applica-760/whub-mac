import Combine
import Foundation
import OSLog
import WhubAgent

@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore(codex: CodexUsageAdapter(), claudeCode: ClaudeCodeUsageAdapter(),
                                        antigravity: AntigravityUsageAdapter(), copilot: CopilotUsageAdapter())

    @Published private var results: [AgentKind: (usage: AgentUsage, isStale: Bool)] = [:]

    var codexUsage: AgentUsage? { results[.codex]?.usage }
    var claudeCodeUsage: AgentUsage? { results[.claudeCode]?.usage }
    var copilotUsage: AgentUsage? { results[.copilot]?.usage }
    var isCodexUsageStale: Bool { isUsageStale(for: .codex) }
    var agents: [AgentKind] { AgentKind.allCases.filter { fetchers[$0] != nil } }

    private let fetchers: [AgentKind: @MainActor () async throws -> AgentUsage]
    private let now: @MainActor () -> Date
    private let sleepUntil: @MainActor (Date) async throws -> Void
    private let logger = Logger(subsystem: "whub.agentusage", category: "refresh")
    private var startupRequested = false
    private var latestRefresh: [AgentKind: Task<Void, Never>] = [:]
    private var resetTasks: [AgentKind: Task<Void, Never>] = [:]

    convenience init(codex: CodexUsageAdapter, claudeCode: ClaudeCodeUsageAdapter? = nil,
                     antigravity: AntigravityUsageAdapter? = nil, copilot: CopilotUsageAdapter? = nil,
                     now: @escaping @MainActor () -> Date = Date.init,
                     sleepUntil: @escaping @MainActor (Date) async throws -> Void = { date in
                         try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
                     }) {
        var fetchers: [AgentKind: @MainActor () async throws -> AgentUsage] = [.codex: codex.fetch]
        if let claudeCode { fetchers[.claudeCode] = claudeCode.fetch }
        if let antigravity { fetchers[.antigravity] = antigravity.fetch }
        if let copilot { fetchers[.copilot] = copilot.fetch }
        self.init(fetchers: fetchers, now: now, sleepUntil: sleepUntil)
    }

    init(fetchers: [AgentKind: @MainActor () async throws -> AgentUsage],
         now: @escaping @MainActor () -> Date = Date.init,
         sleepUntil: @escaping @MainActor (Date) async throws -> Void = { date in
             try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
         }) {
        self.fetchers = fetchers
        self.now = now
        self.sleepUntil = sleepUntil
    }

    deinit {
        resetTasks.values.forEach { $0.cancel() }
    }

    func usage(for agent: AgentKind) -> AgentUsage? {
        results[agent]?.usage
    }

    func isUsageStale(for agent: AgentKind) -> Bool {
        results[agent]?.isStale ?? false
    }

    func loadOnStartup() async {
        guard !startupRequested else { return }
        startupRequested = true
        for agent in agents {
            await enqueueRefresh(for: agent)?.value
        }
    }

    func refreshAfterResponse(from agent: AgentKind) {
        _ = enqueueRefresh(for: agent)
    }

    private func enqueueRefresh(for agent: AgentKind) -> Task<Void, Never>? {
        guard let fetch = fetchers[agent] else { return nil }
        let previous = latestRefresh[agent]
        let refresh = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let usage = try await fetch()
                results[agent] = (usage, false)
            } catch {
                logger.error("\(agent.displayName, privacy: .public) の利用枠を更新できませんでした: \(error.localizedDescription)")
                results[agent]?.isStale = true
            }
            scheduleReset(for: agent)
        }
        latestRefresh[agent] = refresh
        return refresh
    }

    private func scheduleReset(for agent: AgentKind) {
        resetTasks.removeValue(forKey: agent)?.cancel()
        let currentDate = now()
        guard let deadline = usage(for: agent)?.limits.compactMap(\.resetsAt).filter({ $0 > currentDate }).min() else { return }

        resetTasks[agent] = Task { [weak self, sleepUntil] in
            do {
                try await sleepUntil(deadline)
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                self?.logger.error("\(agent.displayName, privacy: .public) のリセット時刻まで待機できませんでした: \(error.localizedDescription)")
                return
            }
            guard let self else { return }
            resetTasks[agent] = nil
            _ = enqueueRefresh(for: agent)
        }
    }
}

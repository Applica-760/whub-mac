import Combine
import OSLog
import WhubAgent

@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore(codex: CodexUsageAdapter(), claudeCode: ClaudeCodeUsageAdapter())

    @Published private var results: [AgentKind: (usage: AgentUsage, isStale: Bool)] = [:]

    var codexUsage: AgentUsage? { results[.codex]?.usage }
    var claudeCodeUsage: AgentUsage? { results[.claudeCode]?.usage }
    var isCodexUsageStale: Bool { results[.codex]?.isStale ?? false }
    var isClaudeCodeUsageStale: Bool { results[.claudeCode]?.isStale ?? false }

    private let codex: CodexUsageAdapter
    private let claudeCode: ClaudeCodeUsageAdapter?
    private let logger = Logger(subsystem: "whub.agentusage", category: "refresh")
    private var startupRequested = false
    private var latestRefresh: [AgentKind: Task<Void, Never>] = [:]

    init(codex: CodexUsageAdapter, claudeCode: ClaudeCodeUsageAdapter? = nil) {
        self.codex = codex
        self.claudeCode = claudeCode
    }

    func loadOnStartup() async {
        guard !startupRequested else { return }
        startupRequested = true
        await enqueueRefresh(for: .codex)?.value
        await enqueueRefresh(for: .claudeCode)?.value
    }

    func refreshAfterResponse(from agent: AgentKind) {
        _ = enqueueRefresh(for: agent)
    }

    private func enqueueRefresh(for agent: AgentKind) -> Task<Void, Never>? {
        let fetch: @MainActor () async throws -> AgentUsage
        switch agent {
        case .codex: fetch = codex.fetch
        case .claudeCode:
            guard let claudeCode else { return nil }
            fetch = claudeCode.fetch
        case .antigravity, .copilot: return nil
        }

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
        }
        latestRefresh[agent] = refresh
        return refresh
    }
}

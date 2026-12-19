import Combine
import WhubAgent

@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore(codex: CodexUsageAdapter())

    @Published private(set) var codexUsage: AgentUsage?
    @Published private(set) var isCodexUsageStale = false

    private let codex: CodexUsageAdapter
    private var startupRequested = false
    private var latestRefresh: Task<Void, Never>?

    init(codex: CodexUsageAdapter) {
        self.codex = codex
    }

    func loadOnStartup() async {
        guard !startupRequested else { return }
        startupRequested = true
        await enqueueCodexRefresh().value
    }

    func refreshAfterResponse(from agent: AgentKind) {
        guard agent == .codex else { return }
        _ = enqueueCodexRefresh()
    }

    private func enqueueCodexRefresh() -> Task<Void, Never> {
        let previous = latestRefresh
        let refresh = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if let usage = try? await codex.fetch() {
                codexUsage = usage
                isCodexUsageStale = false
            } else {
                isCodexUsageStale = codexUsage != nil
            }
        }
        latestRefresh = refresh
        return refresh
    }
}

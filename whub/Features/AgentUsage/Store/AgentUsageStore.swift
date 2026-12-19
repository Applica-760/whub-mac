import Combine

@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore(codex: CodexUsageAdapter())

    @Published private(set) var codexUsage: AgentUsage?

    private let codex: CodexUsageAdapter
    private var startupRequested = false

    init(codex: CodexUsageAdapter) {
        self.codex = codex
    }

    func loadOnStartup() async {
        guard !startupRequested else { return }
        startupRequested = true
        codexUsage = try? await codex.fetch()
    }
}

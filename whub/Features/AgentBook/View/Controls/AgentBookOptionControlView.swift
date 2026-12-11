import SwiftUI
import WhubAgent
import WhubCore

struct AgentBookOptionControlView: View {
    @ObservedObject var store: AgentStore
    let canChangeKind: Bool
    let changeKind: () -> Void
    let hostsError: String?
    let canChangeHost: Bool
    let changeHost: () -> Void
    @Environment(\.isRetainedPageActive) private var isActive

    private var canChange: Bool {
        isActive && store.isConnected && !store.isBusy && !store.isResuming && !store.isChangingModel
    }

    private var models: [AgentBookModelChoice] {
        var seen = Set<String>()
        return store.modelOptions.compactMap { option in
            guard seen.insert(option.modelID).inserted else { return nil }
            return AgentBookModelChoice(options: store.modelOptions.filter { $0.modelID == option.modelID })
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: changeHost) {
                Image(systemName: store.target.systemImage)
                    .font(.system(size: 18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .frame(width: 32, height: 32)
            .glassEffect(.regular, in: .circle)
            .disabled(!isActive || !canChangeHost)
            .accessibilityLabel("次のホストに切り替え")
            .accessibilityValue(store.target.host?.name ?? "ローカル")
            .help(hostsError ?? store.target.host?.name ?? "ローカル")

            Button(action: changeKind) {
                Image(store.agentKind.iconName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .frame(width: 32, height: 32)
            .glassEffect(.regular, in: .circle)
            .disabled(!isActive || !canChangeKind)
            .accessibilityLabel("次のエージェントに切り替え")
            .accessibilityValue(store.agentKind.displayName)
            .help(store.agentKind.displayName)

            Menu {
                if store.isLoadingModelOptions {
                    Text("モデルを読み込み中…")
                } else if let error = store.modelOptionsError {
                    Text(error)
                } else {
                    ForEach(models) { model in
                        Menu {
                            if let option = model.options.first(where: { $0.isDefaultEffort }) {
                                Button("デフォルト") { select(option) }
                                Divider()
                            }
                            ForEach(model.options) { option in
                                Button { select(option) } label: {
                                    if option.id == store.selectedModelOption?.id {
                                        Label(option.effort ?? "指定なし", systemImage: "checkmark")
                                    } else {
                                        Text(option.effort ?? "指定なし")
                                    }
                                }
                                .help(option.description)
                            }
                        } label: {
                            if model.id == store.selectedModelOption?.modelID {
                                Label(model.label, systemImage: "checkmark")
                            } else {
                                Text(model.label)
                            }
                        } primaryAction: {
                            if let option = model.options.first(where: { $0.isDefaultEffort }) { select(option) }
                        }
                    }
                    if models.isEmpty { Text("選択できるモデルはありません。") }
                }
                Divider()
                Button("再読み込み") { reload() }
            } label: {
                let name = store.selectedModelOption.map { Self.modelLabel(for: $0.displayName) } ?? "…"
                Text(name)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .frame(width: 85, height: 32)
            .glassEffect(.regular, in: .capsule)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .padding(.trailing, 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .disabled(!canChange)
            .accessibilityLabel("モデルを選択")
            .help(store.selectedModelOption?.modelID ?? "モデル設定を読み込み中")
        }
        .font(.caption)
        .task(id: "\(store.id):\(isActive && store.isConnected && !store.isResuming)") {
            if isActive && store.isConnected && !store.isResuming {
                await store.loadModelOptions()
            }
        }
    }

    static func modelLabel(for displayName: String) -> String {
        let withoutGPT = displayName.replacingOccurrences(of: "GPT-", with: "", options: .caseInsensitive)
        if let range = withoutGPT.range(of: "Gemini ", options: .caseInsensitive) {
            let trimmed = String(withoutGPT[range.upperBound...])
            if !trimmed.isEmpty { return trimmed }
        }
        return withoutGPT
    }

    private func reload() {
        guard isActive else { return }
        Task { await store.loadModelOptions() }
    }

    private func select(_ option: AgentModelOption) {
        guard canChange else { return }
        Task { await store.changeModel(option) }
    }
}

private struct AgentBookModelChoice: Identifiable {
    let options: [AgentModelOption]
    var id: String { options[0].modelID }
    var label: String {
        AgentBookOptionControlView.modelLabel(for: options[0].displayName)
    }

}

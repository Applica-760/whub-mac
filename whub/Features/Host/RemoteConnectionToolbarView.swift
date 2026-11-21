import SwiftData
import SwiftUI
import WhubCore

struct RemoteConnectionToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            RemoteConnectionToolbarView()
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

struct RemoteConnectionToolbarView: View {
    @Query(sort: \WhubCore.Host.name) private var allHosts: [WhubCore.Host]
    @EnvironmentObject private var connections: RemoteConnectionStore
    private var hosts: [RemoteHost] {
        allHosts.compactMap { $0 as? RemoteHost }
    }

    var body: some View {
        Button {
            Task { await Self.connectAll(allHosts, using: connections) }
        } label: {
            Image(systemName: "network")
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
                .overlay(alignment: .bottomTrailing) {
                    badge(connected: hosts.contains { connections.state(for: $0) == .connected })
                        .offset(x: -2, y: -2)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("リモート接続")
        .accessibilityValue(hosts.contains { connections.state(for: $0) == .connected } ? "接続済み" : "未接続")
        .help("登録済みのリモートホストに接続")
    }

    static func connectAll(_ hosts: [WhubCore.Host], using connections: RemoteConnectionStore) async {
        let attempts = hosts.compactMap { $0 as? RemoteHost }.map { host in
            Task { await connections.connect(host) }
        }
        for attempt in attempts {
            await attempt.value
        }
    }

    private func badge(connected: Bool) -> some View {
        Circle()
            .fill(connected ? Color.green : Color.red)
            .frame(width: 8, height: 8)
    }
}

#if DEBUG
import SwiftData
import SwiftUI
import WhubClient
import WhubCore

struct DownloadUITestApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var connections = RemoteConnectionStore()
    @StateObject private var downloads = DownloadStore()

    var body: some Scene {
        Window("Download UI Test", id: "download-ui-test") {
            DownloadUITestContent()
                .toolbar {
                    AppToolbar(selection: .constant(.editor), showsAgentBook: .constant(false), showsAgentUsage: false)
                }
                .environmentObject(connections)
                .environmentObject(downloads)
                .onAppear { appDelegate.downloads = downloads }
        }
        .defaultSize(width: 1000, height: 550)
        .restorationBehavior(.disabled)
        .modelContainer(for: [WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self], inMemory: true)
    }
}

private struct DownloadUITestContent: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var downloads: DownloadStore

    var body: some View {
        Color.clear
            .task { startDownloadIfRequested() }
    }

    private func startDownloadIfRequested() {
        guard ProcessInfo.processInfo.environment["WHUB_UI_TEST_ACTIVE_DOWNLOAD"] == "1",
              let host = try? HostStore(context: context).addRemote(
                  name: "remote", basePath: "/remote/base", hostname: "example", user: "dev", identityFile: ""
              ),
              let data = try? JSONSerialization.data(withJSONObject: ["a.txt", "b.txt", "c.txt"].map { ["name": $0, "kind": "file"] }),
              let entries = try? JSONDecoder().decode([FilesAPI.FileEntry].self, from: data)
        else { return }
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/DownloadUITests/" + UUID().uuidString)
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app")
        downloads.start(.init(
            projectName: "app",
            targets: entries.map { root.appending($0.name) },
            remoteRoot: root,
            destinationDirectory: directory.appendingPathComponent("2026-12-17_12-00-00"),
            listDirectory: { _ in entries },
            downloadFile: { path, tempURL in
                guard path == "a.txt" else {
                    try? FileManager.default.removeItem(at: directory)
                    try await Task.sleep(for: .seconds(3600))
                    return
                }
                try Data("a".utf8).write(to: tempURL)
            }
        ))
    }
}
#endif

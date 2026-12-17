#if DEBUG
import SwiftData
import SwiftUI
import WhubCore

@main
@MainActor
enum WhubDebugLauncher {
    static func main() {
        if ProcessInfo.processInfo.environment["WHUB_UI_TEST"] == "markdown" {
            MarkdownUITestApp.main()
            return
        }
        if ProcessInfo.processInfo.environment["WHUB_UI_TEST"] == "download" {
            DownloadUITestApp.main()
            return
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            UnitTestHostApp.main()
            return
        }
        WhubApp.main()
    }
}

/// Hosts unit tests without opening the main window or the workspace store.
private struct UnitTestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

private struct MarkdownUITestApp: App {
    var body: some Scene {
        Window("Markdown UI Test", id: "markdown-ui-test") {
            MarkdownView(source: """
                ```swift
                let value = 1
                ```
                """)
        }
        .defaultSize(width: 640, height: 360)
        .restorationBehavior(.disabled)
    }
}

private struct DownloadUITestApp: App {
    @StateObject private var connections = RemoteConnectionStore()
    @StateObject private var downloads = DownloadStore()

    var body: some Scene {
        Window("Download UI Test", id: "download-ui-test") {
            Color.clear
                .toolbar {
                    AppToolbar(selection: .constant(.editor), showsAgentBook: .constant(false))
                }
                .environmentObject(connections)
                .environmentObject(downloads)
        }
        .defaultSize(width: 1000, height: 550)
        .restorationBehavior(.disabled)
        .modelContainer(for: [WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self], inMemory: true)
    }
}
#endif

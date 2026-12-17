import AppKit
import SwiftData
import SwiftUI
import WhubCore

#if !DEBUG
@main
#endif
struct WhubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var files = FilesStore()
    @StateObject private var browser = BrowserStore()
    @StateObject private var agentBook: AgentBookStore
    @StateObject private var remoteConnections: RemoteConnectionStore
    @StateObject private var remoteServers: RemoteServerStore
    private let workspaceContainer: ModelContainer

    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        let connections = RemoteConnectionStore()
        _remoteConnections = StateObject(wrappedValue: connections)
        _remoteServers = StateObject(wrappedValue: RemoteServerStore(connections: connections))
        do {
            let container = try Container.make()
            workspaceContainer = container
            _agentBook = StateObject(wrappedValue: AgentBookStore(context: container.mainContext))
        } catch {
            fatalError("Unable to open workspace store: \(error)")
        }
    }

    var body: some Scene {
        Group {
            WindowGroup {
                AppView()
                    .onExitCommand {}
                    .containerBackground(Color(nsColor: .windowBackgroundColor), for: .window)
                    .environmentObject(files)
                    .environmentObject(files.downloads)
                    .environmentObject(browser)
                    .environmentObject(files.git)
                    .environmentObject(agentBook)
                    .environmentObject(remoteConnections)
                    .environmentObject(remoteServers)
                    .onAppear {
                        appDelegate.downloads = files.downloads
                        appDelegate.remoteConnections = remoteConnections
                        appDelegate.remoteServers = remoteServers
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                        agentBook.disconnect()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        files.checkForExternalChanges()
                    }
            }
            .commands {
                AppCommands(files: files, agentBook: agentBook)
            }

            Settings {
                SettingsView()
            }
        }
        .modelContainer(workspaceContainer)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var downloads: DownloadStore?
    weak var remoteConnections: RemoteConnectionStore?
    weak var remoteServers: RemoteServerStore?
    private var isTerminating = false

    static func terminationInformativeText(hasActiveDownloads: Bool) -> String {
        if hasActiveDownloads {
            return "ダウンロード中のファイルがあり、終了すると転送は中断されます。未保存の編集内容も失われ、実行中のコマンドは中断されます。"
        }
        return "未保存の編集内容は失われ、実行中のコマンドは中断されます。"
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        let alert = NSAlert()
        alert.messageText = "whubを終了しますか？"
        alert.informativeText = Self.terminationInformativeText(
            hasActiveDownloads: downloads?.hasActiveDownloads ?? false
        )
        alert.alertStyle = .warning
        let cancelButton = alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "終了").keyEquivalent = ""
        alert.window.defaultButtonCell = cancelButton.cell as? NSButtonCell
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        downloads?.cancelAll()
        guard let remoteConnections else { return .terminateNow }
        isTerminating = true
        Task {
            await remoteServers?.close()
            await remoteConnections.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

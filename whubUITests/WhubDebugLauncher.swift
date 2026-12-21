#if DEBUG
import SwiftUI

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
        if ProcessInfo.processInfo.environment["WHUB_UI_TEST"] == "pdf" {
            PDFUITestApp.main()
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
#endif

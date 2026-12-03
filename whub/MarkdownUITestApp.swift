#if DEBUG
import SwiftUI

@main
@MainActor
enum WhubDebugLauncher {
    static func main() {
        if CommandLine.arguments.contains("--markdown-ui-test") {
            MarkdownUITestApp.main()
            return
        }
        WhubApp.main()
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
    }
}
#endif

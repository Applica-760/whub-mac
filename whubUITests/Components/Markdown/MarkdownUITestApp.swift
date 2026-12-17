#if DEBUG
import SwiftUI

struct MarkdownUITestApp: App {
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
#endif

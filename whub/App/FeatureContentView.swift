import AppKit
import SwiftUI

struct FeatureContentView: View {
    let selection: FeaturePage
    let explorerFocus: TabPaneFocus
    let contentFocus: TabPaneFocus
    @EnvironmentObject private var files: FilesStore

    var body: some View {
        RetainedPageContainer(selection: selection, focus: explorerFocus) { page in
            page.content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minHeight: 100)
        .background(Color(nsColor: .windowBackgroundColor))
        .environmentObject(files.activeEditor)
        .background(TabPaneFocusView(focus: contentFocus, activatesOnClick: false))
    }
}

enum FeaturePage: CaseIterable, Hashable {
    case editor, browser, overview

    @ViewBuilder func content() -> some View {
        switch self {
        case .editor: EditorView()
        case .browser: BrowserView()
        case .overview: OverviewView()
        }
    }

    var label: String {
        switch self {
        case .editor: "Editor"
        case .browser: "Browser"
        case .overview: "Overview"
        }
    }

    var systemImage: String {
        switch self {
        case .editor: "doc.text"
        case .browser: "globe"
        case .overview: "rectangle.3.group"
        }
    }

    func moved(by offset: Int) -> Self {
        let pages = Self.allCases
        let index = pages.firstIndex(of: self)!
        return pages[((index + offset) % pages.count + pages.count) % pages.count]
    }
}

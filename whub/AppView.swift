import AppKit
import SwiftData
import SwiftUI

extension EnvironmentValues {
    @Entry var openEditor: @MainActor () -> Void = {}
}

struct AppView: View {
    @EnvironmentObject private var files: FilesStore
    @EnvironmentObject private var browser: BrowserStore
    @EnvironmentObject private var agentBook: AgentBookStore
    @Environment(\.modelContext) private var context
    @State private var selectedPage = FeaturePage.editor
    @State private var explorerFocus = ExplorerFocusNavigation()
    @State private var contentFocus = TabPaneFocus()
    @State private var agentBookFocus = TabPaneFocus()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showsAgentBook = true
    @StateObject private var terminal = TerminalStore()

    var body: some View {
        let selection = Binding(get: { selectedPage }, set: selectPage)

        NavigationSplitView(columnVisibility: $columnVisibility) {
            ExplorerView(onFileSelect: {
                selectedPage = .editor
            }, onOpenIssues: { url in
                browser.openIssues(url)
                selectPage(.browser)
            }, store: files.explorer, focus: explorerFocus)
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 640)
        } detail: {
            AppLayout(showsBottom: terminal.isPresented) {
                RetainedPageContainer(selection: selectedPage, focus: explorerFocus.content) { page in
                    page.content(context: context)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
                .frame(minHeight: 100)
                .background(Color(nsColor: .windowBackgroundColor))
                .environmentObject(files.activeEditor)
                .background(TabPaneFocusView(focus: contentFocus, activatesOnClick: false))
            } bottom: {
                TerminalView(store: terminal)
            }
            .inspector(isPresented: $showsAgentBook) {
                AgentBookView(store: agentBook)
                    .environment(\.openEditor, { selectPage(.editor) })
                    .background(TabPaneFocusView(focus: agentBookFocus, activatesOnClick: false))
                    .inspectorColumnWidth(min: 500, ideal: 600, max: 1200)
            }
            .toolbar {
                AppToolbar(selection: selection, showsAgentBook: $showsAgentBook)
            }
        }
        .focusedSceneValue(\.featureActions, FeatureActions(
            selection: selection,
            toggleSidebar: { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly },
            toggleTerminal: { terminal.toggle(context: context) },
            toggleAgentBook: { showsAgentBook.toggle() },
            targetsAgentBook: {
                guard let window = NSApp.keyWindow else { return false }
                return agentBookFocus.contains(window)
            }
        ))
        .navigationTitle("")
        .environment(\.explorerFocusNavigation, explorerFocus)
        .focusedSceneValue(\.toggleExplorerFocus, { explorerFocus.toggle(prefersEditor: selectedPage == .editor) })
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1000, minHeight: 550)
        .modifier(WindowVisibility())
    }

    private func selectPage(_ next: FeaturePage) {
        contentFocus.activate()
        selectedPage = next
    }
}

struct AppLayout<Content: View, Bottom: View>: NSViewControllerRepresentable {
    let showsBottom: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom

    func makeNSViewController(context: Context) -> Controller {
        Controller()
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        let environment = context.environment
        controller.content.top.rootView = AnyView(content.environment(\.self, environment))
        controller.content.bottom.rootView = AnyView(bottom.environment(\.self, environment))
        controller.content.setShowsBottom(showsBottom)
    }

    final class Controller: NSSplitViewController {
        let content = ContentController()

        override func viewDidLoad() {
            super.viewDidLoad()
            splitView.isVertical = true
            splitView.dividerStyle = .thin
            let contentItem = NSSplitViewItem(viewController: content)
            contentItem.minimumThickness = 180
            addSplitViewItem(contentItem)
        }
    }

    final class ContentController: NSSplitViewController {
        let top = NSHostingController(rootView: AnyView(EmptyView()))
        let bottom = NSHostingController(rootView: AnyView(EmptyView()))
        lazy var bottomItem = NSSplitViewItem(viewController: bottom)
        var bottomHeight: CGFloat = 240

        override func loadView() {
            let split = NSSplitView()
            split.isVertical = false
            split.dividerStyle = .thin
            splitView = split
            view = split
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            bottomItem.minimumThickness = 150
            addSplitViewItem(NSSplitViewItem(viewController: top))
        }

        func setShowsBottom(_ shows: Bool) {
            let isShown = splitViewItems.contains(bottomItem)
            if shows && !isShown {
                addSplitViewItem(bottomItem)
                splitView.layoutSubtreeIfNeeded()
                splitView.setPosition(splitView.bounds.height - bottomHeight - splitView.dividerThickness, ofDividerAt: 0)
            } else if !shows && isShown {
                bottomHeight = bottom.view.frame.height
                removeSplitViewItem(bottomItem)
            }
        }
    }
}

enum FeaturePage: CaseIterable, Hashable {
    case editor, browser, overview

    @ViewBuilder func content(context: ModelContext) -> some View {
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

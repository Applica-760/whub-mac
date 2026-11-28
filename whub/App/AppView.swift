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
                FeatureContentView(selection: selectedPage, explorerFocus: explorerFocus.content,
                                   contentFocus: contentFocus)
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
        .focusedSceneValue(\.featureActions, featureActions)
        .navigationTitle("")
        .environment(\.explorerFocusNavigation, explorerFocus)
        .focusedSceneValue(\.toggleExplorerFocus, { explorerFocus.toggle(prefersEditor: selectedPage == .editor) })
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1000, minHeight: 550)
        .modifier(WindowVisibility())
    }

    private var selection: Binding<FeaturePage> {
        Binding(get: { selectedPage }, set: selectPage)
    }

    private var featureActions: FeatureActions {
        FeatureActions(
            selection: selection,
            toggleSidebar: { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly },
            toggleTerminal: { terminal.toggle(context: context) },
            toggleAgentBook: { showsAgentBook.toggle() },
            targetsAgentBook: {
                guard let window = NSApp.keyWindow else { return false }
                return agentBookFocus.contains(window)
            }
        )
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

    func makeNSViewController(context: Context) -> ContentController {
        ContentController()
    }

    func updateNSViewController(_ controller: ContentController, context: Context) {
        let environment = context.environment
        controller.top.rootView = AnyView(content.environment(\.self, environment))
        controller.bottom.rootView = AnyView(bottom.environment(\.self, environment))
        controller.setShowsBottom(showsBottom)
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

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
    @State private var showsSidebar = true
    @State private var showsAgentBook = true
    @StateObject private var terminal = TerminalStore()

    var body: some View {
        let selection = Binding(get: { selectedPage }, set: selectPage)

        AppPaneSplitView(showsSidebar: $showsSidebar, showsBottom: terminal.isPresented,
                         showsAgentBook: $showsAgentBook) {
            ExplorerView(onFileSelect: {
                selectedPage = .editor
            }, onOpenIssues: { url in
                browser.openIssues(url)
                selectPage(.browser)
            }, store: files.explorer, focus: explorerFocus)
        } content: {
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
        } agentBook: {
            AgentBookView(store: agentBook)
                .environment(\.openEditor, { selectPage(.editor) })
                .background(TabPaneFocusView(focus: agentBookFocus, activatesOnClick: false))
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbar {
            AppToolbar(selection: selection, showsSidebar: $showsSidebar, showsAgentBook: $showsAgentBook)
        }
        .focusedSceneValue(\.featureActions, FeatureActions(
            selection: selection,
            toggleSidebar: { showsSidebar.toggle() },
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
        .frame(minWidth: 1000, minHeight: 550)
        .modifier(WindowVisibility())
    }

    private func selectPage(_ next: FeaturePage) {
        contentFocus.activate()
        selectedPage = next
    }
}

struct AppPaneSplitView<Sidebar: View, Content: View, Bottom: View, AgentBook: View>: NSViewControllerRepresentable {
    @Binding var showsSidebar: Bool
    let showsBottom: Bool
    @Binding var showsAgentBook: Bool
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom
    @ViewBuilder let agentBook: AgentBook

    func makeNSViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.sidebarItem.isCollapsed = !showsSidebar
        controller.agentBookItem.isCollapsed = !showsAgentBook
        return controller
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        let environment = context.environment
        controller.sidebar.rootView = AnyView(sidebar
            .environment(\.isRetainedPageActive, environment.isRetainedPageActive && showsSidebar)
            .environment(\.self, environment))
        controller.content.top.rootView = AnyView(content.environment(\.self, environment))
        controller.content.bottom.rootView = AnyView(bottom.environment(\.self, environment))
        controller.content.setShowsBottom(showsBottom)
        controller.agentBook.rootView = AnyView(agentBook
            .environment(\.isRetainedPageActive, environment.isRetainedPageActive && showsAgentBook)
            .environment(\.self, environment))
        controller.visibilityChanged = { sidebar, agentBook in
            if showsSidebar != sidebar { showsSidebar = sidebar }
            if showsAgentBook != agentBook { showsAgentBook = agentBook }
        }
        if controller.sidebarItem.isCollapsed == showsSidebar {
            controller.sidebarItem.animator().isCollapsed = !showsSidebar
        }
        if controller.agentBookItem.isCollapsed == showsAgentBook {
            controller.agentBookItem.animator().isCollapsed = !showsAgentBook
        }
    }

    final class Controller: NSSplitViewController {
        let sidebar = NSHostingController(rootView: AnyView(EmptyView()))
        let content = ContentController()
        let agentBook = NSHostingController(rootView: AnyView(EmptyView()))
        lazy var sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        lazy var agentBookItem = NSSplitViewItem(viewController: agentBook)
        var visibilityChanged: ((Bool, Bool) -> Void)?
        private var observations: [NSKeyValueObservation] = []
        private var hasInitialWidths = false

        override func viewDidLoad() {
            super.viewDidLoad()
            splitView.isVertical = true
            splitView.dividerStyle = .thin
            sidebarItem.minimumThickness = 200
            sidebarItem.maximumThickness = 640
            sidebarItem.canCollapseFromWindowResize = false
            sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            sidebarItem.holdingPriority = .defaultHigh
            let contentItem = NSSplitViewItem(viewController: content)
            contentItem.minimumThickness = 180
            agentBookItem.minimumThickness = 500
            agentBookItem.maximumThickness = 1200
            agentBookItem.canCollapse = true
            agentBookItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            agentBookItem.holdingPriority = .defaultHigh
            addSplitViewItem(sidebarItem)
            addSplitViewItem(contentItem)
            addSplitViewItem(agentBookItem)
            observations = [sidebarItem, agentBookItem].map { item in
                item.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        visibilityChanged?(!sidebarItem.isCollapsed, !agentBookItem.isCollapsed)
                    }
                }
            }
        }

        override func viewDidLayout() {
            super.viewDidLayout()
            guard !hasInitialWidths, view.window?.isVisible == true, splitView.bounds.width > 0 else { return }
            hasInitialWidths = true
            if !sidebarItem.isCollapsed { splitView.setPosition(240, ofDividerAt: 0) }
            if !agentBookItem.isCollapsed {
                splitView.setPosition(splitView.bounds.width - 600 - splitView.dividerThickness, ofDividerAt: 1)
            }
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

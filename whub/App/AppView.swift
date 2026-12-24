import AppKit
import SwiftData
import SwiftUI

struct AppView: View {
    @EnvironmentObject private var files: FilesStore
    @EnvironmentObject private var agentBook: AgentBookStore
    @Environment(\.modelContext) private var context
    @StateObject private var pages = FeaturePageStore()
    @State private var explorerFocus = ExplorerFocusNavigation()
    @State private var agentBookFocus = TabPaneFocus()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showsAgentBook = true
    @StateObject private var terminal = TerminalStore()

    var body: some View {
        AppLayout(columnVisibility: $columnVisibility, showsBottom: terminal.isPresented,
                  showsInspector: $showsAgentBook) {
            FeatureContentView(selection: pages.page, explorerFocus: explorerFocus.content,
                               contentFocus: pages.contentFocus)
        } sidebar: {
            ExplorerView(store: files.explorer, focus: explorerFocus)
        } bottom: {
            TerminalView(store: terminal)
        } inspector: {
            AgentBookView(store: agentBook)
                .background(TabPaneFocusView(focus: agentBookFocus, activatesOnClick: false))
        } toolbar: {
            AppToolbar(selection: selection, showsAgentBook: $showsAgentBook)
        }
        .environmentObject(pages)
        .focusedSceneValue(\.featureActions, featureActions)
        .navigationTitle("")
        .environment(\.explorerFocusNavigation, explorerFocus)
        .focusedSceneValue(\.toggleExplorerFocus, { explorerFocus.toggle(prefersEditor: pages.page == .editor) })
        .frame(minWidth: 1000, minHeight: 550)
        .modifier(WindowVisibility())
        .modifier(AgentBookRequestPanelPresentation(store: agentBook, isRightPaneVisible: showsAgentBook))
    }

    private var selection: Binding<FeaturePage> {
        Binding(get: { pages.page }, set: pages.open)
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
}

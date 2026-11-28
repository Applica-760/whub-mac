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
            explorer
        } detail: {
            AppLayout(showsBottom: terminal.isPresented, showsInspector: $showsAgentBook) {
                FeatureContentView(selection: selectedPage, explorerFocus: explorerFocus.content,
                                   contentFocus: contentFocus)
            } bottom: {
                TerminalView(store: terminal)
            } inspector: {
                agentBookPanel
            } toolbar: {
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

    private var explorer: some View {
        ExplorerView(onFileSelect: {
            selectedPage = .editor
        }, onOpenIssues: { url in
            browser.openIssues(url)
            selectPage(.browser)
        }, store: files.explorer, focus: explorerFocus)
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 640)
    }

    private var agentBookPanel: some View {
        AgentBookView(store: agentBook)
            .environment(\.openEditor, { selectPage(.editor) })
            .background(TabPaneFocusView(focus: agentBookFocus, activatesOnClick: false))
    }

    private func selectPage(_ next: FeaturePage) {
        contentFocus.activate()
        selectedPage = next
    }
}

import SwiftUI

struct AppToolbar: ToolbarContent {
    @FocusedValue(\.featureActions) private var featureActions
    @Binding var selection: FeaturePage
    @Binding var showsSidebar: Bool
    @Binding var showsAgentBook: Bool

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Toggle Sidebar", systemImage: "sidebar.left") { showsSidebar.toggle() }
                .help("Toggle Sidebar (⌘B)")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("ページ", selection: $selection) {
                ForEach(FeaturePage.allCases, id: \.self) { page in
                    Label(page.label, systemImage: page.systemImage).tag(page)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("Term", systemImage: "terminal") {
                featureActions?.toggleTerminal()
            }
            .disabled(featureActions == nil)
            .help("Toggle Terminal (⌘I)")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        RemoteConnectionToolbar()
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("Toggle AgentBook", systemImage: "sidebar.right") {
                showsAgentBook.toggle()
            }
        }
    }
}

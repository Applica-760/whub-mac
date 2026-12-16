import SwiftUI

struct AppToolbar: ToolbarContent {
    @FocusedValue(\.featureActions) private var featureActions
    @Binding var selection: FeaturePage
    @Binding var showsAgentBook: Bool

    var body: some ToolbarContent {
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
            .help("Toggle Terminal (⌘I)")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        RemoteConnectionToolbar()
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            DownloadToolbarView()
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("Toggle AgentBook", systemImage: "sidebar.right") {
                showsAgentBook.toggle()
            }
        }
    }
}

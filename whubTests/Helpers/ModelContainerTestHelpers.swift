import SwiftData
import WhubCore

@MainActor
func testModelContainer(autosaveEnabled: Bool = false) throws -> ModelContainer {
    let container = try ModelContainer(
        for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    container.mainContext.autosaveEnabled = autosaveEnabled
    return container
}

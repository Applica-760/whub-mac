import AppKit
import SwiftData
@testable import WhubCore

@MainActor
enum AgentBookTestHelpers {
    static func workspaceContainer(localBasePath: String? = nil) throws -> ModelContainer {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        if let localBasePath {
            container.mainContext.insert(LocalHost(name: "Local", basePath: localBasePath))
            try container.mainContext.save()
        }
        return container
    }

    static func renderedTexts(in root: AnyObject) -> Set<String> {
        var texts = Set<String>()
        var visited = Set<ObjectIdentifier>()
        func collect(_ element: AnyObject) {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return }
            if let accessibility = element as? any NSAccessibilityProtocol {
                if let value = accessibility.accessibilityValue() as? String, !value.isEmpty { texts.insert(value) }
                if let label = accessibility.accessibilityLabel(), !label.isEmpty { texts.insert(label) }
                if let title = accessibility.accessibilityTitle(), !title.isEmpty { texts.insert(title) }
                for child in accessibility.accessibilityChildren() ?? [] { collect(child as AnyObject) }
            }
            if let nsView = element as? NSView {
                for subview in nsView.subviews { collect(subview) }
            }
        }
        collect(root)
        return texts
    }
}

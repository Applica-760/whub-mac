import Combine

@MainActor
final class FeaturePageStore: ObservableObject {
    @Published var page = FeaturePage.editor
    let contentFocus = TabPaneFocus()

    func open(_ next: FeaturePage) {
        contentFocus.activate()
        page = next
    }
}

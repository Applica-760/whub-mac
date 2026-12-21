import CoreGraphics

struct PDFPresentation {
    enum DisplayMode: Hashable {
        case automatic, singlePage, spread
    }

    private static let automaticSpreadMinimumWidth: CGFloat = 960

    var displayMode: DisplayMode = .automatic
    var showsCover = false
    var page = 1

    func showsSpreads(at width: CGFloat) -> Bool {
        switch displayMode {
        case .automatic: width >= Self.automaticSpreadMinimumWidth
        case .singlePage: false
        case .spread: true
        }
    }

    func rowToMove(by offset: Int, in groups: [[Int]]) -> Int? {
        guard let current = groups.firstIndex(where: { $0.contains(page) }) else { return nil }
        let destination = current + offset
        guard groups.indices.contains(destination) else { return nil }
        return destination
    }
}

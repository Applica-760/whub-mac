import CoreGraphics

struct PDFPresentation {
    enum DisplayMode: Hashable {
        case automatic, singlePage, spread
    }

    private static let automaticSpreadMinimumWidth: CGFloat = 960
    private static let zoomRange: ClosedRange<CGFloat> = 0.25...4
    static let zoomStep: CGFloat = 1.25

    var displayMode: DisplayMode = .automatic
    var showsCover = false
    var page = 1
    private(set) var zoom: CGFloat = 1

    var canZoomIn: Bool { zoom < Self.zoomRange.upperBound }
    var canZoomOut: Bool { zoom > Self.zoomRange.lowerBound }

    mutating func zoom(by factor: CGFloat) {
        guard factor > 1 ? canZoomIn : canZoomOut else { return }
        zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom * factor))
    }

    mutating func zoomToFit(by factor: CGFloat) {
        zoom = min(Self.zoomRange.upperBound, zoom * factor)
    }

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

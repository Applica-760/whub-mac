@MainActor
final class PDFViewerStore {
    private let pageCount: Int
    private var currentPage = 1

    init(pageCount: Int) {
        self.pageCount = pageCount
    }

    func updateCurrentPage(_ page: Int) {
        currentPage = page
    }

    func pageToMove(by offset: Int) -> Int? {
        let destination = currentPage + offset
        guard destination >= 1, destination <= pageCount else { return nil }
        return destination
    }
}

struct PDFPresentation {
    var showsSpreads = false
    var showsCover = false
    var page = 1
}

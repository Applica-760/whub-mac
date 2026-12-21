struct PDFPresentation {
    var showsSpreads = false
    var showsCover = false
    var page = 1

    func rowToMove(by offset: Int, in groups: [[Int]]) -> Int? {
        guard let current = groups.firstIndex(where: { $0.contains(page) }) else { return nil }
        let destination = current + offset
        guard groups.indices.contains(destination) else { return nil }
        return destination
    }
}

import CoreGraphics

struct PDFLayout {
    struct ReadingAnchor {
        let page: Int
        private let fraction: CGFloat

        init(page: Int, verticalCenter: CGFloat, pageFrame: CGRect) {
            self.page = page
            fraction = min(1, max(0, (verticalCenter - pageFrame.minY) / pageFrame.height))
        }

        func scrollOffset(in pageFrame: CGRect, viewportHeight: CGFloat) -> CGFloat {
            max(0, pageFrame.minY + fraction * pageFrame.height - viewportHeight / 2)
        }
    }

    static func pageSize(original: CGSize, availableWidth: CGFloat) -> CGSize {
        let scale = min(1, availableWidth / original.width)
        return CGSize(width: original.width * scale, height: original.height * scale)
    }

    let pageFrames: [CGRect]

    func pageNumber(atVerticalCenter center: CGFloat) -> Int? {
        guard let index = pageFrames.lastIndex(where: { $0.minY <= center }) else { return nil }
        return index + 1
    }

    static func spreads(pageCount: Int, showsCover: Bool) -> [[Int]] {
        guard pageCount > 0 else { return [] }

        var groups = showsCover ? [[1]] : []
        let firstPairedPage = showsCover ? 2 : 1
        for page in stride(from: firstPairedPage, through: pageCount, by: 2) {
            groups.append(page < pageCount ? [page, page + 1] : [page])
        }
        return groups
    }
}

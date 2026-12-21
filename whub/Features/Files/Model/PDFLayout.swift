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

    struct ZoomAnchor {
        let page: Int
        private let fraction: CGFloat
        private let gap: CGFloat

        init(page: Int, verticalCenter: CGFloat, rowFrame: CGRect) {
            self.page = page
            let point = min(rowFrame.maxY, max(rowFrame.minY, verticalCenter))
            fraction = (point - rowFrame.minY) / rowFrame.height
            gap = verticalCenter - point
        }

        func scrollOffset(in rowFrame: CGRect, viewportHeight: CGFloat, maximumOffset: CGFloat) -> CGFloat {
            let center = rowFrame.minY + fraction * rowFrame.height + gap
            return max(0, min(maximumOffset, center - viewportHeight / 2))
        }
    }

    static func pageSize(original: CGSize, availableWidth: CGFloat) -> CGSize {
        let scale = min(1, availableWidth / original.width)
        return CGSize(width: original.width * scale, height: original.height * scale)
    }

    static func displaySize(of page: CGPDFPage) -> CGSize? {
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        return page.rotationAngle.isMultiple(of: 180) ? box.size : CGSize(width: box.height, height: box.width)
    }

    static func drawingTransform(for page: CGPDFPage, in size: CGSize) -> CGAffineTransform? {
        guard let native = displaySize(of: page), size.width > 0, size.height > 0 else { return nil }
        let placement = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: native),
                                                 rotate: 0, preserveAspectRatio: true)
        // Core Graphics maps the crop box at native size; apply zoom separately to allow upscaling.
        let scale = min(size.width / native.width, size.height / native.height)
        return placement
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (size.width - native.width * scale) / 2,
                                             y: (size.height - native.height * scale) / 2))
    }

    static func fittingScale(for pages: [CGSize], in size: CGSize, spacing: CGFloat) -> CGFloat? {
        let gaps = CGFloat(max(0, pages.count - 1)) * spacing
        let width = pages.reduce(0) { $0 + $1.width }
        guard let height = pages.map(\.height).max(), height > 0, width > 0,
              size.width > gaps, size.height > 0 else { return nil }
        return min((size.width - gaps) / width, size.height / height)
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

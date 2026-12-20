import CoreGraphics

struct PDFLayout {
    let pageFrames: [CGRect]

    func pageNumber(atVerticalCenter center: CGFloat) -> Int? {
        guard let index = pageFrames.lastIndex(where: { $0.minY <= center }) else { return nil }
        return index + 1
    }
}

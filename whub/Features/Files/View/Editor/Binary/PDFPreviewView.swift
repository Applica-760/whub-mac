import AppKit
import CoreGraphics
import PDFKit
import SwiftUI

struct PDFPreviewView: View {
    let fileURL: URL
    @Binding var presentation: PDFPresentation
    @State private var content: PDFPreviewContent?

    var body: some View {
        Group {
            switch content {
            case .document(let document):
                PDFPageScrollView(document: document, presentation: $presentation)
            case .unavailable(let message):
                Text(message)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: fileURL) {
            content = PDFPreviewContent(fileURL: fileURL)
        }
    }
}

enum PDFPreviewContent {
    case document(PDFDocument)
    case unavailable(String)

    init(fileURL: URL) {
        if let pdf = PDFDocument(url: fileURL) {
            if pdf.isLocked {
                self = .unavailable("このPDFはパスワードでロックされています")
                return
            }
            if pdf.pageCount > 0 {
                self = .document(pdf)
                return
            }
        }
        self = .unavailable("PDFが破損しているため開けません")
    }
}

private struct PDFPageScrollView: View {
    let document: PDFDocument
    @Binding var presentation: PDFPresentation
    @State private var position = ScrollPosition(y: 0)
    @State private var readingAnchor: PDFLayout.ReadingAnchor?
    @State private var bodyFocus = TabPaneFocus()

    private let spacing: CGFloat = 8

    var body: some View {
        GeometryReader { container in
            let showsSpreads = presentation.showsSpreads(at: container.size.width)
            VStack(spacing: 0) {
                PDFToolbarView(displayMode: $presentation.displayMode, showsCover: $presentation.showsCover,
                               showsSpreads: showsSpreads, currentPage: presentation.page, pageCount: document.pageCount)
                Divider()
                pageScroll(width: max(1, container.size.width - 2 * spacing), showsSpreads: showsSpreads)
            }
        }
    }

    private func pageScroll(width: CGFloat, showsSpreads: Bool) -> some View {
        GeometryReader { viewport in
            let groups = showsSpreads
                ? PDFLayout.spreads(pageCount: document.pageCount, showsCover: presentation.showsCover)
                : (1...document.pageCount).map { [$0] }
            let pageWidth = showsSpreads ? max(1, (width - spacing) / 2) : width
            let rows = rows(for: width, pageWidth: pageWidth, groups: groups)
            let layout = PDFLayout(pageFrames: rows.map(\.frame))
            ScrollView {
                LazyVStack(spacing: spacing) {
                    ForEach(rows, id: \.pageIDs) { row in
                        HStack(alignment: .top, spacing: spacing) {
                            ForEach(row.pages) { pageLayout in
                                let pageNumber = pageLayout.id
                                if let page = document.page(at: pageNumber - 1),
                                   let pageRef = page.pageRef {
                                    PDFPageCanvas(page: pageRef)
                                        .frame(width: pageLayout.size.width, height: pageLayout.size.height)
                                        .accessibilityLabel("ページ \(pageNumber)")
                                }
                            }
                        }
                        .frame(width: width, height: row.frame.height, alignment: .top)
                    }
                }
                .padding(.top, spacing)
                .padding(.bottom, max(spacing, viewport.size.height - (rows.last?.frame.height ?? 0)))
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($position)
            .background {
                TabPaneFocusView(focus: bodyFocus) { event in
                    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
                    let offset: Int
                    switch event.specialKey {
                    case .leftArrow: offset = -1
                    case .rightArrow: offset = 1
                    default: return false
                    }
                    if let index = presentation.rowToMove(by: offset, in: groups),
                       let page = rows[index].pages.first?.id {
                        let frame = rows[index].frame
                        presentation.page = page
                        readingAnchor = PDFLayout.ReadingAnchor(page: page, verticalCenter: frame.minY + viewport.size.height / 2,
                                                                pageFrame: frame)
                        position.scrollTo(y: frame.minY)
                    }
                    return true
                }
            }
            .onChange(of: rows, initial: true) {
                if let readingAnchor,
                   let frame = rows.lazy.compactMap({ $0.pageFrame(for: readingAnchor.page) }).first {
                    position.scrollTo(y: readingAnchor.scrollOffset(in: frame, viewportHeight: viewport.size.height))
                } else if presentation.page > 1,
                          let frame = rows.lazy.compactMap({ $0.pageFrame(for: presentation.page) }).first {
                    position.scrollTo(y: frame.minY)
                }
            }
            .onScrollGeometryChange(for: CGRect.self) { geometry in
                geometry.visibleRect
            } action: { previous, visible in
                let center = visible.midY
                guard previous.width == visible.width, position.isPositionedByUser,
                      let index = layout.pageNumber(atVerticalCenter: center),
                      let first = rows[index - 1].pages.first else { return }
                let row = rows[index - 1]
                let page = row.pageFrame(for: presentation.page) == nil ? first.id : presentation.page
                if let frame = row.pageFrame(for: page) {
                    readingAnchor = PDFLayout.ReadingAnchor(page: page, verticalCenter: center, pageFrame: frame)
                }
                if presentation.page != page {
                    presentation.page = page
                }
            }
        }
    }

    private func rows(for width: CGFloat, pageWidth: CGFloat, groups: [[Int]]) -> [PDFPageRow] {
        var y = spacing
        return groups.map { group in
            let pages = group.map { pageNumber in
                let fallback = CGSize(width: pageWidth, height: pageWidth)
                guard let pageRef = document.page(at: pageNumber - 1)?.pageRef else {
                    return PDFPagePlacement(id: pageNumber, size: fallback)
                }
                let box = pageRef.getBoxRect(.cropBox)
                guard box.width > 0, box.height > 0 else {
                    return PDFPagePlacement(id: pageNumber, size: fallback)
                }
                let original = pageRef.rotationAngle.isMultiple(of: 180)
                    ? box.size
                    : CGSize(width: box.height, height: box.width)
                return PDFPagePlacement(id: pageNumber, size: PDFLayout.pageSize(original: original, availableWidth: pageWidth))
            }
            let height = pages.map(\.size.height).max() ?? pageWidth
            let frame = CGRect(x: 0, y: y, width: width, height: height)
            y += height + spacing
            return PDFPageRow(pages: pages, frame: frame)
        }
    }
}

private struct PDFPageRow: Equatable {
    let pages: [PDFPagePlacement]
    let frame: CGRect

    var pageIDs: [Int] { pages.map(\.id) }

    func pageFrame(for page: Int) -> CGRect? {
        guard let size = pages.first(where: { $0.id == page })?.size else { return nil }
        return CGRect(origin: frame.origin, size: size)
    }
}

private struct PDFPagePlacement: Identifiable, Equatable {
    let id: Int
    let size: CGSize
}

private struct PDFPageCanvas: View {
    let page: CGPDFPage
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.withCGContext { graphics in
                graphics.setFillColor(gray: 1, alpha: 1)
                graphics.fill(bounds)
                graphics.translateBy(x: 0, y: bounds.height)
                graphics.scaleBy(x: 1, y: -1)
                graphics.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
                graphics.drawPDFPage(page)
            }
        }
        .background {
            if colorScheme == .light {
                Rectangle()
                    .fill(.background)
                    .shadow(color: Color(nsColor: .shadowColor).opacity(0.16), radius: 4, y: 1)
            }
        }
    }
}

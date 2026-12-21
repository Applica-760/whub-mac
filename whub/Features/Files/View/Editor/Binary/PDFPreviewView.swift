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
    private enum ZoomAlignment {
        case readingPosition, viewportCenter(PDFLayout.ZoomAnchor), fittedRow
    }

    let document: PDFDocument
    @Binding var presentation: PDFPresentation
    @State private var position = ScrollPosition(y: 0)
    @State private var readingAnchor: PDFLayout.ReadingAnchor?
    @State private var bodyFocus = TabPaneFocus()
    @State private var viewportHeight: CGFloat = 0
    @State private var visibleScrollY: CGFloat = 0
    @State private var zoomAlignment: ZoomAlignment?

    private let spacing: CGFloat = 8

    var body: some View {
        GeometryReader { container in
            let showsSpreads = presentation.showsSpreads(at: container.size.width)
            let width = max(1, container.size.width - 2 * spacing)
            let groups = showsSpreads
                ? PDFLayout.spreads(pageCount: document.pageCount, showsCover: presentation.showsCover)
                : (1...document.pageCount).map { [$0] }
            let pageWidth = showsSpreads ? max(1, (width - spacing) / 2) : width
            let rows = rows(pageWidth: pageWidth, groups: groups)
            VStack(spacing: 0) {
                PDFToolbarView(displayMode: $presentation.displayMode, showsCover: $presentation.showsCover,
                               showsSpreads: showsSpreads, currentPage: presentation.page, pageCount: document.pageCount,
                               canZoomIn: presentation.canZoomIn, canZoomOut: presentation.canZoomOut,
                               zoomIn: { changeZoom(by: PDFPresentation.zoomStep) },
                               zoomOut: { changeZoom(by: 1 / PDFPresentation.zoomStep) },
                               fit: { fitPage(in: rows, width: width) })
                Divider()
                pageScroll(rows: rows, groups: groups, width: width)
            }
        }
    }

    private func pageScroll(rows: [PDFPageRow], groups: [[Int]], width: CGFloat) -> some View {
        GeometryReader { viewport in
            ScrollView([.vertical, .horizontal]) {
                pageRows(rows, width: width, viewportHeight: viewport.size.height)
            }
            .scrollPosition($position)
            .background {
                TabPaneFocusView(focus: bodyFocus, onScrollWheel: { event in
                    handleZoomScroll(event, rows: rows, viewportHeight: viewport.size.height)
                }) { event in
                    handlePageKey(event, groups: groups, rows: rows, viewportHeight: viewport.size.height)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            .onChange(of: rows, initial: true) {
                restorePosition(in: rows, width: width, viewportHeight: viewport.size.height)
            }
            .onScrollGeometryChange(for: CGRect.self) { geometry in
                geometry.visibleRect
            } action: { previous, visible in
                guard zoomAlignment == nil else { return }
                visibleScrollY = visible.minY
                guard previous.width == visible.width, position.isPositionedByUser else { return }
                updateReadingPosition(in: rows, center: visible.midY)
            }
        }
    }

    private func pageRows(_ rows: [PDFPageRow], width: CGFloat, viewportHeight: CGFloat) -> some View {
        let contentWidth = contentWidth(in: rows, minimum: width)
        return LazyVStack(spacing: spacing) {
            ForEach(rows, id: \.pageIDs) { row in
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(row.pages) { pageLayout in
                        let pageNumber = pageLayout.id
                        if let page = document.page(at: pageNumber - 1), let pageRef = page.pageRef {
                            PDFPageCanvas(page: pageRef)
                                .frame(width: pageLayout.size.width, height: pageLayout.size.height)
                                .accessibilityLabel("ページ \(pageNumber)")
                        }
                    }
                }
                .frame(width: contentWidth, height: row.frame.height, alignment: .top)
            }
        }
        .padding(.top, spacing)
        .padding(.bottom, bottomPadding(for: rows, viewportHeight: viewportHeight))
        .padding(.horizontal, spacing)
    }

    private func handleZoomScroll(_ event: NSEvent, rows: [PDFPageRow], viewportHeight: CGFloat) -> Bool {
        guard event.modifierFlags.contains(.command), event.scrollingDeltaY != 0 else { return false }
        let factor = pow(PDFPresentation.zoomStep, event.scrollingDeltaY / 60)
        if case .viewportCenter = zoomAlignment {
            presentation.zoom(by: factor)
        } else {
            let center = visibleScrollY + viewportHeight / 2
            let layout = PDFLayout(pageFrames: rows.map(\.frame))
            let index = (layout.pageNumber(atVerticalCenter: center) ?? 1) - 1
            if rows.indices.contains(index), let page = rows[index].pages.first?.id {
                let anchor = PDFLayout.ZoomAnchor(page: page, verticalCenter: center, rowFrame: rows[index].frame)
                changeZoom(by: factor, alignment: .viewportCenter(anchor))
            }
        }
        return true
    }

    private func changeZoom(by factor: CGFloat, alignment: ZoomAlignment = .readingPosition) {
        let previousZoom = presentation.zoom
        presentation.zoom(by: factor)
        if presentation.zoom != previousZoom { zoomAlignment = alignment }
    }

    private func handlePageKey(_ event: NSEvent, groups: [[Int]], rows: [PDFPageRow], viewportHeight: CGFloat) -> Bool {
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
            readingAnchor = PDFLayout.ReadingAnchor(page: page, verticalCenter: frame.minY + viewportHeight / 2,
                                                    pageFrame: frame)
            position.scrollTo(y: frame.minY)
        }
        return true
    }

    private func fitPage(in rows: [PDFPageRow], width: CGFloat) {
        let available = CGSize(width: width, height: viewportHeight - 2 * spacing)
        guard let row = rows.first(where: { $0.pageFrame(for: presentation.page) != nil }),
              let scale = PDFLayout.fittingScale(for: row.pages.map(\.size), in: available, spacing: spacing) else { return }
        let previousZoom = presentation.zoom
        readingAnchor = nil
        presentation.zoomToFit(by: scale)
        if presentation.zoom == previousZoom {
            centerPage(in: rows, width: width, y: row.frame.minY)
        } else {
            zoomAlignment = .fittedRow
        }
    }

    private func centerPage(in rows: [PDFPageRow], width: CGFloat, y: CGFloat) {
        position.scrollTo(x: (contentWidth(in: rows, minimum: width) - width) / 2, y: y)
    }

    private func contentWidth(in rows: [PDFPageRow], minimum: CGFloat) -> CGFloat {
        max(minimum, rows.map(\.frame.width).max() ?? 0)
    }

    private func bottomPadding(for rows: [PDFPageRow], viewportHeight: CGFloat) -> CGFloat {
        max(spacing, viewportHeight - (rows.last?.frame.height ?? 0))
    }

    private func restorePosition(in rows: [PDFPageRow], width: CGFloat, viewportHeight: CGFloat) {
        let pageFrame = rows.lazy.compactMap { $0.pageFrame(for: presentation.page) }.first
        let readingOffset = readingAnchor.flatMap { anchor in
            rows.lazy.compactMap { $0.pageFrame(for: anchor.page) }.first.map { frame in
                anchor.scrollOffset(in: frame, viewportHeight: viewportHeight)
            }
        } ?? (presentation.page > 1 ? pageFrame?.minY : nil)

        switch zoomAlignment {
        case .readingPosition:
            centerPage(in: rows, width: width, y: readingOffset ?? 0)
        case .viewportCenter(let anchor):
            if let row = rows.first(where: { $0.pageFrame(for: anchor.page) != nil }) {
                let bottom = (rows.last?.frame.maxY ?? 0) + bottomPadding(for: rows, viewportHeight: viewportHeight)
                let offset = anchor.scrollOffset(in: row.frame, viewportHeight: viewportHeight,
                                                 maximumOffset: bottom - viewportHeight)
                centerPage(in: rows, width: width, y: offset)
                visibleScrollY = offset
                updateReadingPosition(in: rows, center: offset + viewportHeight / 2)
            }
        case .fittedRow:
            if let pageFrame { centerPage(in: rows, width: width, y: pageFrame.minY) }
        case nil:
            if let readingOffset { position.scrollTo(y: readingOffset) }
        }
        zoomAlignment = nil
    }

    private func updateReadingPosition(in rows: [PDFPageRow], center: CGFloat) {
        let layout = PDFLayout(pageFrames: rows.map(\.frame))
        guard let index = layout.pageNumber(atVerticalCenter: center), let first = rows[index - 1].pages.first else { return }
        let row = rows[index - 1]
        let page = row.pageFrame(for: presentation.page) == nil ? first.id : presentation.page
        if let frame = row.pageFrame(for: page) {
            readingAnchor = PDFLayout.ReadingAnchor(page: page, verticalCenter: center, pageFrame: frame)
        }
        if presentation.page != page { presentation.page = page }
    }

    private func rows(pageWidth: CGFloat, groups: [[Int]]) -> [PDFPageRow] {
        var y = spacing
        return groups.map { group in
            let pages = group.map { pageNumber in
                let baseSize = pageSize(pageNumber, availableWidth: pageWidth)
                let size = CGSize(width: baseSize.width * presentation.zoom, height: baseSize.height * presentation.zoom)
                return PDFPagePlacement(id: pageNumber, size: size)
            }
            let height = pages.map(\.size.height).max() ?? 0
            let width = pages.reduce(0) { $0 + $1.size.width } + CGFloat(pages.count - 1) * spacing
            let frame = CGRect(x: 0, y: y, width: width, height: height)
            y += height + spacing
            return PDFPageRow(pages: pages, frame: frame)
        }
    }

    private func pageSize(_ number: Int, availableWidth: CGFloat) -> CGSize {
        let fallback = CGSize(width: availableWidth, height: availableWidth)
        guard let page = document.page(at: number - 1)?.pageRef,
              let original = PDFLayout.displaySize(of: page) else { return fallback }
        return PDFLayout.pageSize(original: original, availableWidth: availableWidth)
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
                guard let transform = PDFLayout.drawingTransform(for: page, in: size) else { return }
                graphics.translateBy(x: 0, y: bounds.height)
                graphics.scaleBy(x: 1, y: -1)
                graphics.concatenate(transform)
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

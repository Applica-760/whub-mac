import SwiftUI

struct PDFToolbarView: View {
    @Binding var displayMode: PDFPresentation.DisplayMode
    @Binding var showsCover: Bool
    let showsSpreads: Bool
    let currentPage: Int
    let pageCount: Int
    let canZoomIn: Bool
    let canZoomOut: Bool
    let zoomIn: () -> Void
    let zoomOut: () -> Void
    let fit: () -> Void

    var body: some View {
        HStack {
            Picker("表示モード", selection: $displayMode) {
                Text("自動").tag(PDFPresentation.DisplayMode.automatic)
                Text("単ページ").tag(PDFPresentation.DisplayMode.singlePage)
                Text("見開き").tag(PDFPresentation.DisplayMode.spread)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Toggle("表紙あり", isOn: $showsCover)
                .disabled(!showsSpreads)
            if !showsSpreads {
                Text("\(currentPage) / \(pageCount)")
                    .monospacedDigit()
            }
            Spacer()
            Group {
                Button("縮小", systemImage: "minus", action: zoomOut)
                    .disabled(!canZoomOut)
                Button("拡大", systemImage: "plus", action: zoomIn)
                    .disabled(!canZoomIn)
                Button("全体表示", systemImage: "arrow.down.right.and.arrow.up.left", action: fit)
            }
            .labelStyle(.iconOnly)
        }
        .padding(8)
    }
}

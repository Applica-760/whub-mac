import SwiftUI

struct PDFToolbarView: View {
    @Binding var displayMode: PDFPresentation.DisplayMode
    @Binding var showsCover: Bool
    let showsSpreads: Bool
    let currentPage: Int
    let pageCount: Int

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
        }
        .padding(8)
    }
}

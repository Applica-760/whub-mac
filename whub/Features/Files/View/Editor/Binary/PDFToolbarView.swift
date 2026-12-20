import SwiftUI

struct PDFToolbarView: View {
    @Binding var showsSpreads: Bool
    @Binding var showsCover: Bool

    var body: some View {
        HStack {
            Picker("表示モード", selection: $showsSpreads) {
                Text("単ページ").tag(false)
                Text("見開き").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Toggle("表紙あり", isOn: $showsCover)
                .disabled(!showsSpreads)
            Spacer()
        }
        .padding(8)
    }
}

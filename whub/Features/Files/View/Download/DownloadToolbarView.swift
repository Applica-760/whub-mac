import SwiftUI

struct DownloadToolbarView: View {
    @State private var isPresented = false

    var body: some View {
        Button("Downloads", systemImage: "arrow.down.circle") {
            isPresented.toggle()
        }
        .accessibilityIdentifier("downloads.toolbar")
        .help("Downloads")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Downloads")
                    .font(.headline)
                Text("ダウンロードはありません")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 320, alignment: .leading)
            .padding(16)
        }
    }
}

import AppKit
import Combine
import SwiftUI
import SwiftData
import WhubClient

struct RemoteFileView: View {
    @EnvironmentObject private var editor: EditorStore
    @EnvironmentObject private var files: FilesStore
    let hostID: PersistentIdentifier
    let path: String
    let editorID: String

    private var store: RemoteEditorStore { editor.remote }
    private var location: FileLocation { .remote(hostID: hostID, path: path) }
    private var git: RemoteGitStore? {
        files.explorer.selectedLocation.flatMap { files.git.remoteGitStores[$0] }
    }
    private var showsMarkdownPreview: Bool { editor.markdownPreviews.contains(location) }

    private var isImage: Bool { store.fileStores[location]?.isImage == true }
    private var hasImage: Bool { store.fileStores[location]?.image != nil }

    var body: some View {
        let remote = store.fileStores[location]
        let isPDF = location.kind.isPDF
        let isLoadingPDF = if isPDF, case .loading = remote?.state { true } else { false }
        VStack(spacing: 0) {
            switch remote?.state {
            case .loading:
                if isPDF {
                    ProgressView()
                        .controlSize(remote?.pdfFile == nil ? .regular : .small)
                        .frame(maxWidth: .infinity, maxHeight: remote?.pdfFile == nil ? .infinity : nil)
                        .padding(8)
                }
            case let .failed(message):
                if isPDF, let remote {
                    VStack(spacing: 8) {
                        Text(message).foregroundStyle(.orange)
                        Button("リロード", action: remote.refresh)
                    }
                    .padding(8)
                } else {
                    Text("\(message)\n\(isImage ? (hasImage ? "前回の画像を表示しています。" : "リロードで再取得できます。") : (store.file(for: location) == nil ? "リロードで再取得できます。" : "本文・編集内容は保持されています。最新状態を確認できません。"))")
                        .foregroundStyle(.orange).padding(8)
                }
            case .disconnected:
                Text(isImage ? "切断しました。" : "切断しました。編集内容は保持されています。")
                    .foregroundStyle(.orange).padding(8)
            case .loaded, nil:
                EmptyView()
            }
            if let message = remote?.message {
                Text(message).foregroundStyle(.orange).padding(8)
            }
            if let remote, let pdfFile = remote.pdfFile {
                PDFPreviewView(fileURL: pdfFile.url, presentation: Binding(
                    get: { remote.pdfPresentation }, set: { remote.pdfPresentation = $0 }
                ))
                .id(pdfFile.url)
            } else if let image = store.fileStores[location]?.image {
                ImagePreviewView(image: image).accessibilityLabel(location.name)
            } else if let file = store.file(for: location), case let .text(source) = file.content {
                MarkdownSplitView(source: source, showsPreview: showsMarkdownPreview) {
                    if let git {
                        RemoteCodeEditorView(git: git, location: location, file: file, source: source, editorID: editorID)
                    } else {
                        TextView(state: file, editorID: editorID, onEdit: {}, source: source,
                                       language: location.kind.highlightLanguage, hunks: [], location: location)
                            .background(Color(nsColor: .textBackgroundColor))
                    }
                }
            } else if !isLoadingPDF {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(location)
    }
}

private struct RemoteCodeEditorView: View {
    @ObservedObject var git: RemoteGitStore
    let location: FileLocation
    let file: EditContentStore
    let source: String
    let editorID: String
    @StateObject private var diffStore = GitLineStore()
    @State private var usageID = UUID()
    @Environment(\.isRetainedPageActive) private var isActive
    @Environment(\.retainedPageActivity) private var activity

    private var path: String? {
        let prefix = git.root.path == "/" ? "/" : git.root.path + "/"
        guard case let .remote(hostID, _) = location, case let .remote(rootHostID, _) = git.root,
              hostID == rootHostID, location.path.hasPrefix(prefix) else { return nil }
        return String(location.path.dropFirst(prefix.count))
    }

    private var baseline: String? {
        guard git.isConnected, git.watchError == nil, git.errorMessage == nil,
              let path, let diff = git.diffs[path], diff.content.type == "text" else { return nil }
        return diff.content.before
    }

    var body: some View {
        TextView(state: file, editorID: editorID, onEdit: {}, source: source,
                       language: location.kind.highlightLanguage,
                       hunks: diffStore.hunks(for: location, source: source), location: location)
            .background(Color(nsColor: .textBackgroundColor))
            .onReceive(activity?.isActive.eraseToAnyPublisher() ?? Just(isActive).eraseToAnyPublisher()) {
                diffStore.setActive($0)
                updateUsage($0)
            }
            .onDisappear { diffStore.setActive(false); updateUsage(false) }
            .task(id: RemoteCodeDiffID(baseline: baseline, source: source, isActive: diffStore.isActive)) {
                guard diffStore.isActive, activity?.isActive.value ?? isActive else { return }
                diffStore.setBaseline(location: location, source: baseline)
                await diffStore.update(source: source)
            }
    }

    private func updateUsage(_ active: Bool) {
        git.setUsage(id: usageID, listVisible: false, visibleDiffPaths: active ? Set(path.map { [$0] } ?? []) : [])
    }
}

private struct RemoteCodeDiffID: Equatable {
    let baseline: String?
    let source: String
    let isActive: Bool
}

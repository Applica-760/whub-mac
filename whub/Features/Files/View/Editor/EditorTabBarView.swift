import AppKit
import SwiftUI
import WhubGit

struct EditorTabBarView: View {
    @EnvironmentObject private var store: EditorStore
    @EnvironmentObject private var gitStore: GitStore
    @EnvironmentObject private var files: FilesStore
    let tabFocus: TabPaneFocus
    let editorID: String
    var onToggleDiff: (FileLocation) -> Void = { _ in }
    let onShowPreview: (FileLocation) -> Void

    var body: some View {
        TabBarContainer(
            ids: store.tabs,
            selection: store.selectedTab,
            select: selectTab,
            close: { location in
                tabFocus.activate()
                store.close(location)
            },
            canClose: { _ in true },
            move: store.move,
            isShortcutTarget: tabFocus.contains,
            contextMenu: { location in
                ExplorerContextMenu(location: location, isDirectory: false, basePath: files.explorer.treeBasePath,
                                    tabMenu: true,
                                    previewVisible: store.selectedTab == location && !store.isShowingDiff(location)
                                        && store.markdownPreviews.contains(location),
                                    diffVisible: store.isShowingDiff(location),
                                    onAction: { action, location in
                                        if case .showPreview = action { onShowPreview(location) }
                                    }, onShowDiff: onToggleDiff)
            }
        ) { location, isSelected, actions in
            let isDiff = store.isShowingDiff(location)
            let iconName = isDiff ? "arrow.left.arrow.right" : location.localURL != nil ? location.kind.iconName : "network"
            let helpText = isDiff ? "\(location.path) — HEAD ↔ 保存済み" : location.localURL == nil ? location.path : ""
            TabBar(
                title: isDiff ? "\(location.name) · Diff" : location.name,
                icon: Image(systemName: iconName),
                isSelected: isSelected,
                isTemporary: location == store.temporaryTab,
                titleColor: tabTitleColor(for: location, isDiff: isDiff),
                status: tabStatus(for: location),
                openAction: { store.open(location) },
                action: actions.select,
                closeAction: actions.close
            )
            .help(helpText)
        }
    }

    private func tabTitleColor(for location: FileLocation, isDiff: Bool) -> Color? {
        guard !isDiff, let fileURL = location.localURL else { return nil }
        switch gitStore.changes[fileURL.standardizedFileURL] {
        case .added: return Color(nsColor: .systemGreen)
        case .modified, .deleted: return Color(nsColor: .systemOrange)
        case nil: return nil
        }
    }

    private func tabStatus(for location: FileLocation) -> (color: Color, label: String)? {
        switch location {
        case .local:
            guard let fileStore = store.local.fileStores[location] else { return nil }
            if fileStore.diskMessage != nil { return (.orange, "外部変更・読み込みエラー") }
            return fileStore.document.hasUnsavedChanges ? (.primary, "未保存") : nil
        case .remote:
            guard let fileStore = store.remote.fileStores[location] else { return nil }
            if fileStore.message != nil { return (.orange, "保存・外部変更の確認が必要") }
            if fileStore.isSaving { return (.secondary, "保存中") }
            return fileStore.hasUnsavedChanges ? (.primary, "未保存") : nil
        }
    }

    private func selectTab(_ location: FileLocation) {
        tabFocus.activate()
        store.select(location)
        DispatchQueue.main.async {
            guard store.selectedTab == location, !store.isShowingDiff(location),
                  let editor = store.file(for: location)?.editorViews.views[editorID]?.documentView,
                  let window = editor.window, tabFocus.contains(window) else { return }
            window.makeFirstResponder(editor)
        }
    }
}

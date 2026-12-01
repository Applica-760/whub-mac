import AppKit
import SwiftUI

struct AppLayout<Content: View, Sidebar: View, Bottom: View, Inspector: View, Toolbar: ToolbarContent>: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    let showsBottom: Bool
    @Binding var showsInspector: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let bottom: Bottom
    @ViewBuilder let inspector: Inspector
    @ToolbarContentBuilder let toolbar: Toolbar

    var body: some View {
        GeometryReader { geometry in
            let sidebarMin: CGFloat = 200
            let inspectorMin: CGFloat = 500
            let extraWidth = geometry.size.width - 200 - sidebarMin - inspectorMin
            let sidebarMax = min(640, sidebarMin + extraWidth / 2)
            let inspectorMax = min(1200, inspectorMin + extraWidth - (sidebarMax - sidebarMin))

            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
                    .navigationSplitViewColumnWidth(min: sidebarMin, ideal: 240, max: sidebarMax)
            } detail: {
                BottomSplit(showsBottom: showsBottom, content: content, bottom: bottom)
                    .inspector(isPresented: $showsInspector) {
                        inspector
                            .inspectorColumnWidth(min: inspectorMin, ideal: min(600, inspectorMax), max: inspectorMax)
                    }
                    .toolbar {
                        toolbar
                    }
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    private struct BottomSplit: NSViewControllerRepresentable {
        let showsBottom: Bool
        let content: Content
        let bottom: Bottom

        func makeNSViewController(context: Context) -> ContentController {
            ContentController()
        }

        func updateNSViewController(_ controller: ContentController, context: Context) {
            let environment = context.environment
            controller.top.rootView = AnyView(content.environment(\.self, environment))
            controller.bottom.rootView = AnyView(bottom.environment(\.self, environment))
            controller.setShowsBottom(showsBottom)
        }

        final class ContentController: NSSplitViewController {
            let top = NSHostingController(rootView: AnyView(EmptyView()))
            let bottom = NSHostingController(rootView: AnyView(EmptyView()))
            lazy var bottomItem = NSSplitViewItem(viewController: bottom)
            var bottomHeight: CGFloat = 240

            override func loadView() {
                let split = NSSplitView()
                split.isVertical = false
                split.dividerStyle = .thin
                splitView = split
                view = split
            }

            override func viewDidLoad() {
                super.viewDidLoad()
                bottomItem.minimumThickness = 150
                addSplitViewItem(NSSplitViewItem(viewController: top))
            }

            func setShowsBottom(_ shows: Bool) {
                let isShown = splitViewItems.contains(bottomItem)
                if shows && !isShown {
                    addSplitViewItem(bottomItem)
                    splitView.layoutSubtreeIfNeeded()
                    splitView.setPosition(splitView.bounds.height - bottomHeight - splitView.dividerThickness, ofDividerAt: 0)
                } else if !shows && isShown {
                    bottomHeight = bottom.view.frame.height
                    removeSplitViewItem(bottomItem)
                }
            }
        }
    }
}

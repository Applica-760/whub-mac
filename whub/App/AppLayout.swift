import AppKit
import SwiftUI

private let inspectorCollapseWidth: CGFloat = 1400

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
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 640)
        } detail: {
            BottomSplit(showsBottom: showsBottom, content: content, bottom: bottom)
                .toolbar {
                    toolbar
                }
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: $showsInspector) {
            inspector
                .inspectorColumnWidth(min: 500, ideal: 600, max: 1200)
        }
        .background(WindowResizeObserver(collapseWidth: inspectorCollapseWidth) {
            if showsInspector {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    showsInspector = false
                }
            }
        })
    }

    private struct WindowResizeObserver: NSViewRepresentable {
        let collapseWidth: CGFloat
        let onCollapseInspector: () -> Void

        func makeNSView(context: Context) -> ObserverView {
            ObserverView(collapseWidth: collapseWidth, onCollapseInspector: onCollapseInspector)
        }

        func updateNSView(_ view: ObserverView, context: Context) {
            view.onCollapseInspector = onCollapseInspector
        }

        final class ObserverView: NSView {
            let collapseWidth: CGFloat
            var onCollapseInspector: () -> Void
            private var lastWidth: CGFloat?

            init(collapseWidth: CGFloat, onCollapseInspector: @escaping () -> Void) {
                self.collapseWidth = collapseWidth
                self.onCollapseInspector = onCollapseInspector
                super.init(frame: .zero)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let center = NotificationCenter.default
                center.removeObserver(self)
                guard let window else {
                    lastWidth = nil
                    return
                }
                lastWidth = window.frame.width
                center.addObserver(self, selector: #selector(windowDidResize),
                                   name: NSWindow.didResizeNotification, object: window)
            }

            @objc private func windowDidResize(_ notification: Notification) {
                guard let window = notification.object as? NSWindow else { return }
                let newWidth = window.frame.width
                let previousWidth = lastWidth
                lastWidth = newWidth
                if let previousWidth, previousWidth >= collapseWidth, newWidth < collapseWidth {
                    onCollapseInspector()
                }
            }

            deinit {
                NotificationCenter.default.removeObserver(self)
            }
        }
    }

    private struct Hosted<Body: View>: View {
        let content: Body
        let environment: EnvironmentValues
        let isActive: Bool

        var body: some View {
            content
                .environment(\.self, environment)
                .environment(\.isRetainedPageActive, environment.isRetainedPageActive && isActive)
        }
    }

    private struct BottomSplit: NSViewControllerRepresentable {
        let showsBottom: Bool
        let content: Content
        let bottom: Bottom

        func makeNSViewController(context: Context) -> ContentController {
            ContentController(content: content, bottom: bottom, environment: context.environment)
        }

        func updateNSViewController(_ controller: ContentController, context: Context) {
            controller.update(showsBottom: showsBottom, content: content, bottom: bottom, environment: context.environment)
        }

        final class ContentController: NSSplitViewController {
            let top: NSHostingController<Hosted<Content>>
            let bottom: NSHostingController<Hosted<Bottom>>
            lazy var bottomItem = NSSplitViewItem(viewController: bottom)
            var bottomHeight: CGFloat = 240

            init(content: Content, bottom: Bottom, environment: EnvironmentValues) {
                top = NSHostingController(rootView: Hosted(content: content, environment: environment, isActive: true))
                self.bottom = NSHostingController(rootView: Hosted(content: bottom, environment: environment, isActive: false))
                top.sizingOptions = []
                self.bottom.sizingOptions = []
                super.init(nibName: nil, bundle: nil)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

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

            func update(showsBottom: Bool, content: Content, bottom: Bottom, environment: EnvironmentValues) {
                top.rootView = Hosted(content: content, environment: environment, isActive: true)
                self.bottom.rootView = Hosted(content: bottom, environment: environment, isActive: showsBottom)
                setShowsBottom(showsBottom)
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

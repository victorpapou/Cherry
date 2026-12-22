import AppKit
import YattFFIBindings
import YattUI

/// The task pane, hosted in an `NSSplitViewItem(inspectorWithViewController:)`.
///
/// AppKit owns the safe area, the collapse animation, the window-corner
/// clipping and, importantly, the pane's material: an inspector split item
/// supplies it itself (verified against a SwiftUI `.inspector` on the same
/// backdrop — dark `#1C1C1C` over `#1E1E1E`, light `#FBFBFB`). When this
/// controller filled the pane with an opaque color, the material disappeared;
/// the root is therefore deliberately transparent. This controller places
/// the pane's titlebar buttons and the detail content with Auto Layout.
///
/// The titlebar buttons (pane toggle, close) live in the window's native
/// toolbar, in the inspector's own section after the inspector tracking
/// separator (see `MainWindowFactory`); this controller is only the detail
/// content.
@MainActor
final class InspectorViewController: NSViewController {
    private let content = DetailPaneView()
    var detail: DetailPaneView { content }

    var onTick: ((String, () -> Void) -> Void)? {
        get { content.onTick }
        set { content.onTick = newValue }
    }

    /// Shows a task's page (or nothing when `taskId` is `nil`).
    func show(taskId: String?, column: ColumnId, store: BoardStore?) {
        content.show(taskId: taskId, column: column, store: store)
    }

    /// Esc in the page.
    var onOpenTask: ((String) -> Void)? {
        get { content.onOpenTask }
        set { content.onOpenTask = newValue }
    }

    func refreshProps() { content.refreshProps() }

    var barCheck: ((Bool?, String?) -> Void)? {
        get { content.barCheck }
        set { content.barCheck = newValue }
    }

    func tickTitle() { content.tickTitle() }

    /// Saves what is still waiting in the page.
    func flush() {
        content.bodyEditor?.flush()
        content.pageEditor?.flushPendingRename()
    }

    /// The pane is shut: playing videos close.
    func closeVideos() {
        content.endFind()
        content.bodyEditor?.closeVideos()
    }

    var onPlace: ((PanePlace?) -> Void)? {
        get { content.onPlace }
        set { content.onPlace = newValue }
    }

    var onWidth: ((CGFloat) -> Void)? {
        get { content.onWidth }
        set { content.onWidth = newValue }
    }

    var pillRoom: ((NSView) -> CGFloat?)? {
        get { content.pillRoom }
        set { content.pillRoom = newValue }
    }

    func step(_ by: Int) { content.step(by) }
    func timerMoved() { content.placePill() }

    var onEscape: (() -> Void)? {
        get { content.onEscape }
        set { content.onEscape = newValue }
    }

    override func loadView() {
        // The system inspector item paints its own material behind this view;
        // painting a background here would hide it. The mock's pane is an
        // opaque `#121212`, the native material is translucent — the owner
        // chose the native material (2026-12-11: «у сайдбара должен быть
        // материал .inspector»).
        let root = PaneRoot()
        root.page = content
        view = root
        // From the window's own edge down to the end of the bar, and still.
        content.fadeTop = 52
        content.bottomRoom = Layout.columnFooterHeight
        content.bleeds = true

        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The page itself stops at the toolbar; what scrolls past shows
            // through above it (`bleeds`).
            content.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }
}

/// The stuck checkbox and the arrows stand in the bar, above the page's own
/// bounds, where a click would not find them.
private final class PaneRoot: NSView {
    weak var page: DetailPaneView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        page?.hitHead(convert(point, from: superview), from: self) ?? super.hitTest(point)
    }
}

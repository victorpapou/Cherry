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

    var onTick: ((String, () -> Void) -> Void)? {
        get { content.onTick }
        set { content.onTick = newValue }
    }

    /// Shows a task's page (or nothing when `taskId` is `nil`).
    func show(taskId: String?, column: ColumnId, store: BoardStore?) {
        content.show(taskId: taskId, column: column, store: store)
    }

    /// Esc in the page.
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
        let root = NSView()
        view = root
        content.fadeTop = 32

        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The page stops at the toolbar: run under it, the system lays
            // its own hard-edged plate there (owner 2026-12-14). Its own
            // fade is the soft edge.
            content.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }
}

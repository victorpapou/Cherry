import AppKit
import YattFFIBindings
import YattUI

/// A task's page in a window of its own (owner 2026-12-13): the panel's page,
/// one window a task.
@MainActor
final class NoteWindows: NSObject, NSWindowDelegate {
    static let open = Notification.Name("yatt.openNote")
    private let store: BoardStore
    private var windows: [String: (window: NSWindow, pane: DetailPaneView)] = [:]

    init(store: BoardStore) {
        self.store = store
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(asked(_:)), name: Self.open, object: nil)
        NotificationCenter.default.addObserver(
            forName: BoardStore.filterChanged, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                for window in NSApp.windows { window.contentView?.repaintTexts() }
            }
        }
    }

    @objc private func asked(_ note: Notification) {
        if let taskId = note.object as? String { show(taskId) }
    }

    /// The tasks whose notes stand open.
    var openTaskIds: [String] { Array(windows.keys) }

    /// The notes that stood open at the last quit come back; the tasks that
    /// are gone are skipped quietly (owner 2026-12-15).
    func restore(_ taskIds: [String]) {
        for id in taskIds where windows[id] == nil && found(id) != nil { show(id) }
    }

    private func found(_ taskId: String) -> (ColumnId, TaskRow)? {
        for column in ColumnId.all {
            if let row = store.snapshot(column).first(where: { $0.taskId == taskId }) { return (column, row) }
        }
        return nil
    }

    func show(_ taskId: String) {
        if let open = windows[taskId] { return open.window.makeKeyAndOrderFront(nil) }
        guard let (column, row) = found(taskId) else { return NSSound.beep() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = row.title
        // No bar of its own under the traffic lights: the page is the window.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // An empty bar sets the lights in and down, as on the board.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.backgroundColor = Palette.contentBG
        let pane = DetailPaneView()
        // As far under the lights as the page stands from the side.
        pane.topTrim = 13
        pane.fadeTop = 76
        window.contentView = pane
        window.setContentSize(NSSize(width: 440, height: 560))
        // Each one a step down from the last.
        window.center()
        let step = CGFloat(windows.count) * 24
        window.setFrameOrigin(NSPoint(x: window.frame.minX + step, y: window.frame.minY - step))
        // Where the task's note stood, it stands again (owner 2026-12-15);
        // the cascade is only for the first open.
        window.setFrameAutosaveName("Note-\(taskId)")
        window.delegate = self
        pane.onEscape = { [weak window] in window?.performClose(nil) }
        windows[taskId] = (window, pane)
        window.layoutIfNeeded()
        if let red = window.standardWindowButton(.closeButton) {
            pane.sideInset = red.convert(red.bounds, to: nil).minX
        }
        pane.show(taskId: taskId, column: column, store: store)
        window.makeKeyAndOrderFront(nil)
    }

    /// The board changed: every open note follows; a deleted task's closes.
    func refresh() {
        for (taskId, open) in windows {
            guard let (column, row) = found(taskId) else {
                open.window.close()
                continue
            }
            open.window.title = row.title
            open.pane.show(taskId: taskId, column: column, store: store)
        }
    }

    /// Saves what is still waiting.
    func flush() {
        for open in windows.values {
            open.pane.bodyEditor?.flush()
            open.pane.pageEditor?.flushPendingRename()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let taskId = windows.first(where: { $0.value.window === window })?.key else { return }
        flush()
        windows[taskId] = nil
    }
}

extension NSView {
    /// Every text view below draws again.
    func repaintTexts() {
        if self is NSTextView { needsDisplay = true }
        subviews.forEach { $0.repaintTexts() }
    }
}

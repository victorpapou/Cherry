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
    private var headers: [String: NoteHeader] = [:]
    /// The note goes back into the board's sidebar.
    var onDock: ((String) -> Void)?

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
        pane.pinsCheck = false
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
        let dock = addDockButton(to: window, taskId: taskId)
        let header = addHeader(to: window, before: dock)
        header?.title.stringValue = row.title
        headers[taskId] = header
        pane.onScrolled = { [weak pane, weak header] in
            guard let pane, let header else { return }
            header.check.editor = pane.pageEditor
            header.check.needsDisplay = true
            header.show(pane.titleGone(under: Self.headerHeight))
        }
        window.layoutIfNeeded()
        if let red = window.standardWindowButton(.closeButton) {
            pane.sideInset = red.convert(red.bounds, to: nil).minX
        }
        pane.show(taskId: taskId, column: column, store: store)
        window.makeKeyAndOrderFront(nil)
    }

    /// «Back to the sidebar», at the end of the lights' row.
    private func addDockButton(to window: NSWindow, taskId: String) -> NSView? {
        guard let lights = window.standardWindowButton(.closeButton), let titlebar = lights.superview else { return nil }
        let button = BareButton(symbol: "sidebar.right")
        button.setAccessibilityLabel(L10n.Chrome.openInSidebar)
        button.toolTip = L10n.Chrome.openInSidebar
        button.press = { [weak self, weak window] in
            guard let self, let window else { return }
            flush()
            window.close()
            onDock?(taskId)
        }
        // The focus mode has no sidebar to return to.
        button.isHidden = FocusMode.isOn
        button.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(button, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor, constant: -Layout.toolbarSpacing),
            button.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
            button.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        NotificationCenter.default.addObserver(
            forName: FocusMode.changed, object: nil, queue: .main
        ) { [weak button] _ in
            MainActor.assumeIsolated { button?.isHidden = FocusMode.isOn }
        }
        return button
    }

    private static let headerHeight: CGFloat = 52

    /// The small checkbox and the title, centred in the bar as a native title,
    /// no wider than the page under them.
    private func addHeader(to window: NSWindow, before dock: NSView?) -> NoteHeader? {
        guard let dock, let zoom = window.standardWindowButton(.zoomButton), let titlebar = zoom.superview
        else { return nil }
        let header = NoteHeader()
        titlebar.addSubview(header, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            header.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
            header.widthAnchor.constraint(lessThanOrEqualToConstant: Layout.paneContentMaxWidth),
            header.leadingAnchor.constraint(greaterThanOrEqualTo: zoom.trailingAnchor, constant: Layout.toolbarSpacing),
            header.trailingAnchor.constraint(lessThanOrEqualTo: dock.leadingAnchor, constant: -Layout.toolbarSpacing),
            header.centerYAnchor.constraint(equalTo: zoom.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        return header
    }

    func windowDidBecomeKey(_ notification: Notification) { tint(notification, key: true) }

    func windowDidResignKey(_ notification: Notification) { tint(notification, key: false) }

    private func tint(_ notification: Notification, key: Bool) {
        guard let window = notification.object as? NSWindow,
              let taskId = windows.first(where: { $0.value.window === window })?.key else { return }
        headers[taskId]?.title.textColor = key ? Palette.textPrimary : Palette.textSecondary
    }

    /// The board changed: every open note follows; a deleted task's closes.
    func refresh() {
        for (taskId, open) in windows {
            guard let (column, row) = found(taskId) else {
                open.window.close()
                continue
            }
            open.window.title = row.title
            headers[taskId]?.title.stringValue = row.title
            open.pane.show(taskId: taskId, column: column, store: store)
        }
    }

    /// The timer moved: the time and its reason follow.
    func refreshProps() {
        for open in windows.values { open.pane.refreshProps() }
    }

    /// ⌘Z while a note window is the key one; false when none is.
    func performUndo(redo: Bool) -> Bool {
        guard let key = NSApp.keyWindow, windows.values.contains(where: { $0.window === key }) else { return false }
        if key.firstResponder is TableView.Cell { key.makeFirstResponder(nil) }
        flush()
        if let editor = key.firstResponder as? ColumnTextView {
            editor.performUndo(redo: redo)
        } else {
            do { try store.dispatch([redo ? .redo : .undo]) } catch { NSSound.beep() }
        }
        return true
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
        headers[taskId] = nil
    }
}

/// A title too long for its room melts away at the end instead of «…».
private final class FadingLabel: NSTextField {
    private static let fade: CGFloat = 32

    override var stringValue: String {
        didSet { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard intrinsicContentSize.width > bounds.width + 0.5, bounds.width > Self.fade else {
            layer?.mask = nil
            return
        }
        let mask = CAGradientLayer()
        mask.frame = bounds
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: Double(1 - Self.fade / bounds.width)), 1]
        layer?.mask = mask
    }
}

/// A note window's header once its title has scrolled away, as a native large
/// title folds into the bar.
private final class NoteHeader: NSView {
    let check = PinnedCheck()
    let title = FadingLabel(labelWithString: "")
    private var shown = false

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        alphaValue = 0
        wantsLayer = true
        title.font = .systemFont(ofSize: Typography.taskSize, weight: .semibold)
        title.textColor = Palette.textPrimary
        title.lineBreakMode = .byClipping
        title.maximumNumberOfLines = 1
        title.wantsLayer = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        check.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(check)
        addSubview(title)
        let side = Layout.checkboxSize + 2 * PinnedCheck.margin
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: leadingAnchor),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: side),
            check.heightAnchor.constraint(equalToConstant: side),
            title.leadingAnchor.constraint(equalTo: check.trailingAnchor),
            title.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Unseen, it takes no clicks: the bar drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        Glide.alpha(self, to: on ? 1 : 0, law: Motion.fast.eased)
    }
}

extension NSView {
    /// Every text view below draws again.
    func repaintTexts() {
        if self is NSTextView { needsDisplay = true }
        subviews.forEach { $0.repaintTexts() }
    }
}

import AppKit
import YattFFIBindings
import CherryUI

/// A task's page in a window of its own (owner 2026-12-13): the panel's page,
/// one window a task.
@MainActor
final class NoteWindows: NSObject, NSWindowDelegate {
    static let open = Notification.Name("cherry.openNote")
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

    func pane(of taskId: String) -> DetailPaneView? { windows[taskId]?.pane }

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
        pane.headLine = Self.headerHeight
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
        pane.onOpenTask = { [weak self, weak pane] id in
            if let pane { self?.turn(pane, to: id) }
        }
        let dock = addDockButton(to: window)
        let stepper = addStepper(to: window, pane: pane, before: dock)
        let header = addHeader(to: window, before: stepper ?? dock)
        let place = addPlace(to: window, before: stepper ?? dock)
        pane.onPlace = { [weak stepper, weak place] at in
            stepper?.set(at)
            place?.set(at)
        }
        header?.title.stringValue = row.title
        headers[taskId] = header
        pane.onScrolled = { [weak pane, weak header, weak place] in
            guard let pane, let header else { return }
            header.leading?.constant = pane.barEnd
            let gone = pane.titleGone(under: Self.headerHeight)
            header.show(gone)
            place?.show(!gone)
        }
        window.layoutIfNeeded()
        if let zoom = window.standardWindowButton(.zoomButton) {
            pane.barLead = zoom.convert(zoom.bounds, to: nil).maxX + 12
            place?.lead?.constant = pane.barLead ?? 0
        }
        if let red = window.standardWindowButton(.closeButton) {
            // The signs stand under the first light, middle to middle (owner 2026-12-22).
            pane.sideInset = red.convert(red.bounds, to: nil).midX - Layout.checkboxSize / 2
            pane.boxLead = red.convert(red.bounds, to: nil).minX - pane.sideInset
        }
        if let middle = window.standardWindowButton(.miniaturizeButton) {
            // The words start at the second light's left edge.
            let light = middle.convert(middle.bounds, to: nil)
            pane.textStep = light.minX - pane.sideInset - Layout.letterBearing
        }
        // The title stands by its box, wherever the lights put that.
        pane.titleStep = pane.boxLead + Layout.pageCheckboxSize + Layout.pageTitleGap
        // The window folds its subtasks on its own (owner 2026-12-23).
        pane.foldKey = SubtasksFold.windowKey
        pane.show(taskId: taskId, column: column, store: store)
        window.makeKeyAndOrderFront(nil)
    }

    /// A note window turns to a parent or a subtask in place.
    private func turn(_ pane: DetailPaneView, to taskId: String) {
        if let open = windows[taskId] { return open.window.makeKeyAndOrderFront(nil) }
        guard let old = windows.first(where: { $0.value.pane === pane }), let (column, row) = found(taskId)
        else { return NSSound.beep() }
        flush()
        windows[old.key] = nil
        windows[taskId] = old.value
        headers[taskId] = headers.removeValue(forKey: old.key)
        old.value.window.title = row.title
        headers[taskId]?.title.stringValue = row.title
        pane.show(taskId: taskId, column: column, store: store)
    }

    /// «Back to the sidebar», at the end of the lights' row.
    private func addDockButton(to window: NSWindow) -> NSView? {
        guard let lights = window.standardWindowButton(.closeButton), let titlebar = lights.superview else { return nil }
        let button = BareButton(symbol: "sidebar.right")
        button.setAccessibilityLabel(L10n.Chrome.openInSidebar)
        button.toolTip = L10n.Chrome.openInSidebar
        button.press = { [weak self, weak window] in
            guard let self, let window,
                  let taskId = windows.first(where: { $0.value.window === window })?.key else { return }
            flush()
            window.close()
            onDock?(taskId)
        }
        // The focus mode has no sidebar to return to.
        Presence.set(button, shown: !FocusMode.isOn, animated: false)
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
            MainActor.assumeIsolated {
                if let button { Presence.set(button, shown: !FocusMode.isOn) }
            }
        }
        return button
    }

    private static let headerHeight: CGFloat = 52

    /// «2/8» and the chevrons, left of the dock button.
    private func addStepper(to window: NSWindow, pane: DetailPaneView, before dock: NSView?) -> PaneStepper? {
        guard let dock, let titlebar = dock.superview else { return nil }
        let step = PaneStepper()
        step.step = { [weak pane] in pane?.step($0) }
        titlebar.addSubview(step, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            step.trailingAnchor.constraint(equalTo: dock.leadingAnchor, constant: -Layout.buttonGap / 2),
            step.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            step.widthAnchor.constraint(equalToConstant: PaneStepper.width),
            step.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        return step
    }

    /// The column's name, where the folded title comes after it.
    private func addPlace(to window: NSWindow, before end: NSView?) -> PlaceLabel? {
        guard let end, let titlebar = end.superview else { return nil }
        let place = PlaceLabel()
        titlebar.addSubview(place, positioned: .above, relativeTo: nil)
        let lead = place.leadingAnchor.constraint(equalTo: titlebar.leadingAnchor)
        place.lead = lead
        NSLayoutConstraint.activate([
            lead,
            place.trailingAnchor.constraint(equalTo: end.leadingAnchor, constant: -Layout.toolbarSpacing),
            place.centerYAnchor.constraint(equalTo: end.centerYAnchor),
            place.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        return place
    }

    /// The title, in the bar beside the box once it has scrolled away.
    private func addHeader(to window: NSWindow, before dock: NSView?) -> NoteHeader? {
        guard let dock, let zoom = window.standardWindowButton(.zoomButton), let titlebar = zoom.superview
        else { return nil }
        let header = NoteHeader()
        titlebar.addSubview(header, positioned: .above, relativeTo: nil)
        // The title follows the box, wherever the arrows have pushed it.
        let leading = header.leadingAnchor.constraint(equalTo: titlebar.leadingAnchor)
        header.leading = leading
        NSLayoutConstraint.activate([
            leading,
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

/// A note window's header once its title has scrolled away, as a native large
/// title folds into the bar.
private final class NoteHeader: NSView {
    var leading: NSLayoutConstraint?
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
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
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

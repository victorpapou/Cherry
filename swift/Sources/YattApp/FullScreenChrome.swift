import AppKit
import YattUI

/// The window's own row of controls at the head (owner 2026-12-25: «переведем
/// у нас тоже на такое» — Radian's way, no NSToolbar): the archive's button
/// and the pane's check, stepper, pop-out and close stand in the window's
/// frame view the whole time, laid out by hand over the system's empty bar.
/// They never move in or out of anything, so their glass composites as any
/// ordinary view's — and Presence plays its full flight, blur included,
/// which a real toolbar item never renders. In full screen nothing is
/// re-parented either: the system's own title bar, with its lights and the
/// window's name, simply slides over the same controls with the menu bar.
@MainActor
final class FullScreenChrome: NSObject, NSWindowDelegate {
    private weak var window: NSWindow?
    private weak var split: NSSplitViewController?
    private weak var inspectorItem: NSSplitViewItem?
    private let archive, toggle, close, check, step: NSView
    private var trailingHelp: NSLayoutConstraint?
    private var checkLead: NSLayoutConstraint?
    private var centerYs: [NSLayoutConstraint] = []
    /// Stands the tabs and the badge in the given head; the bool is full screen.
    private let tabs: (NSView, Bool) -> Void
    private var collapseWatch: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var full = false

    init(
        window: NSWindow, split: NSSplitViewController, inspectorItem: NSSplitViewItem,
        archive: NSView, toggle: NSView, close: NSView, check: NSView, step: NSView,
        tabs: @escaping (NSView, Bool) -> Void
    ) {
        self.window = window
        self.split = split
        self.inspectorItem = inspectorItem
        self.archive = archive
        self.toggle = toggle
        self.close = close
        self.check = check
        self.step = step
        self.tabs = tabs
        super.init()
        mount()
        observers = [NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followPane(animated: true) } }]
        collapseWatch = inspectorItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.followPane(animated: true) }
        }
    }

    /// The bar's row, once for the window's life: centred in the strip the
    /// empty system's bar still draws (52 pt, `Layout.titlebarHeight`), the
    /// pane's own buttons at the window's trailing edge, the archive at the
    /// main area's end — the same places the system's bar held them, by the
    /// same tokens (`toolbarSpacing` to an edge, `buttonGap` in a group).
    private func mount() {
        guard let window, let head = window.contentView?.superview else { return }
        var placed: [NSLayoutConstraint] = []
        for control in [archive, toggle, close, check, step] {
            control.removeFromSuperview()
            control.translatesAutoresizingMaskIntoConstraints = false
            head.addSubview(control, positioned: .above, relativeTo: nil)
            let centerY = control.centerYAnchor.constraint(
                equalTo: head.topAnchor, constant: Layout.titlebarHeight / 2)
            centerYs.append(centerY)
            placed.append(centerY)
        }
        for control in [archive, toggle, close] {
            placed += [
                control.widthAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
                control.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
            ]
        }
        placed += [
            check.widthAnchor.constraint(equalToConstant: FoldedTaskHeader.width),
            check.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
            step.widthAnchor.constraint(equalToConstant: PaneStepper.width),
            step.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
            step.trailingAnchor.constraint(
                equalTo: toggle.leadingAnchor, constant: -Layout.buttonGap / 2),
            close.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -Layout.toolbarSpacing),
            toggle.trailingAnchor.constraint(
                equalTo: close.leadingAnchor, constant: -Layout.buttonGap),
        ]
        // The archive and the check follow the pane's leading edge: the
        // archive ends the main area, the check opens the pane's own row.
        let help = archive.trailingAnchor.constraint(equalTo: head.trailingAnchor)
        let lead = check.leadingAnchor.constraint(equalTo: head.trailingAnchor)
        trailingHelp = help
        checkLead = lead
        placed += [help, lead]
        NSLayoutConstraint.activate(placed)
        followPane(animated: false)
    }

    /// The archive's filter takes the archive's own slot while its page is
    /// up: the two are never up together. Mounted into the head, above the
    /// pane that may lie over the board.
    func pinInMainSlot(_ view: NSView) {
        guard let window, let head = window.contentView?.superview else { return }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        head.addSubview(view, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: archive.trailingAnchor),
            view.centerYAnchor.constraint(equalTo: archive.centerYAnchor),
        ])
    }

    func window(
        _ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
    }

    func windowWillEnterFullScreen(_ notification: Notification) { set(full: true) }

    // Only the tabs give the lights their room on the way out; the rest
    // waits for the window to arrive.
    func windowWillExitFullScreen(_ notification: Notification) {
        if let head = window?.contentView?.superview { tabs(head, false) }
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { set(full: false) }

    func windowDidEnterFullScreen(_ notification: Notification) { keepHead() }

    func windowDidExitFullScreen(_ notification: Notification) { set(full: false) }

    /// Nothing to restore by hand any more — the system slides the bar back
    /// itself; the hook stays so the way out still goes through one place.
    func willLeave() {
        keepHead()
    }

    /// Full screen: the system's bar (empty, with the lights) hides and
    /// slides over on hover as the system means it to; the window's own
    /// controls stand still at the head either way. The tabs step away from
    /// the lights' edge, the page keeps the bar's height under them.
    func set(full: Bool) {
        guard full != self.full, let window, let split, let head = window.contentView?.superview else { return }
        self.full = full
        // The bar's visibility is never touched by hand: `.autoHideToolbar`
        // slides it — lights and all — with the system's own animation, so
        // they never pop in or out at the transition's cuts (owner 2026-12-25).
        if !full { split.view.additionalSafeAreaInsets.top = 0 }
        let row = full ? Layout.titlebarCompactHeight : Layout.titlebarHeight
        for centerY in centerYs { centerY.constant = row / 2 }
        keepHead()
        tabs(head, full)
    }

    /// The page keeps the bar's height at its head, whatever the system's own
    /// title bar takes of it on the way in and out.
    private func keepHead() {
        guard full, let window, let split, let content = window.contentView else { return }
        let taken = max(0, content.frame.height - window.contentLayoutRect.maxY)
        split.view.additionalSafeAreaInsets.top = max(0, Layout.titlebarCompactHeight - taken)
    }

    func windowDidResize(_ notification: Notification) { keepHead() }

    /// The archive stands by the pane's edge, the pane's own buttons only
    /// while it is open — in and out of full screen alike.
    private func followPane(animated: Bool) {
        guard let pane = inspectorItem else { return }
        for control in [toggle, close, check] {
            Presence.set(control, shown: !pane.isCollapsed, animated: animated)
        }
        (step as? PaneStepper)?.setAway(pane.isCollapsed, animated: animated)
        let width = pane.isCollapsed ? 0 : pane.viewController.view.frame.width
        trailingHelp?.constant = -width - Layout.toolbarSpacing
        checkLead?.constant = -width + Layout.toolbarSpacing
    }
}

/// Every way out of full screen (the green light, ⌃⌘F, Esc) goes through here.
final class MainWindow: NSWindow {
    override func toggleFullScreen(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { (delegate as? FullScreenChrome)?.willLeave() }
        super.toggleFullScreen(sender)
    }
}

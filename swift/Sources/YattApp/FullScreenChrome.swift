import AppKit
import YattUI

/// Full screen (owner 2026-12-20, «нативный вид, табы не двигай»): the bar's
/// controls move into the window and stand still at its head, so the system's
/// own title bar, with its lights and the window's name, slides over them with
/// the menu bar.
@MainActor
final class FullScreenChrome: NSObject, NSWindowDelegate {
    /// One control of the toolbar and the holder it came out of.
    struct Control {
        let view: NSView
        let holder: NSView
    }

    private weak var window: NSWindow?
    private weak var split: NSSplitViewController?
    private let help, toggle, close, check, step: Control
    private var checkLead: NSLayoutConstraint?
    /// Stands the tabs and the badge in the given head; the bool is full screen.
    private let tabs: (NSView, Bool) -> Void
    private var placed: [NSLayoutConstraint] = []
    private var trailing: (help: NSLayoutConstraint, window: NSView)?
    private var observers: [NSObjectProtocol] = []
    private var full = false

    init(
        window: NSWindow, split: NSSplitViewController,
        help: Control, toggle: Control, close: Control, check: Control, step: Control,
        tabs: @escaping (NSView, Bool) -> Void
    ) {
        self.window = window
        self.split = split
        self.help = help
        self.toggle = toggle
        self.close = close
        self.check = check
        self.step = step
        self.tabs = tabs
        super.init()
        observers = [NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followPane() } }]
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

    // The controls go back to the bar only here: asked for while the window
    // is still leaving, the bar stays hidden and they would vanish.
    func windowDidExitFullScreen(_ notification: Notification) { set(full: false) }

    /// The bar comes back while the window is still whole: asked for on the
    /// way out it stays hidden to the end, and the lights leave compact and
    /// jump into place (owner 2026-12-20).
    func willLeave() {
        guard full else { return }
        window?.toolbar?.isVisible = true
        window?.titleVisibility = .hidden
        window?.titlebarAppearsTransparent = true
        keepHead()
    }

    func set(full: Bool) {
        guard full != self.full, let window, let split, let head = window.contentView?.superview else { return }
        self.full = full
        NSLayoutConstraint.deactivate(placed)
        placed = []
        trailing = nil
        // The system's own bar: lights and name, opaque over the controls.
        window.toolbar?.isVisible = !full
        window.titleVisibility = full ? .visible : .hidden
        window.titlebarAppearsTransparent = !full
        if full {
            for control in [help, toggle, close, check, step] {
                control.view.removeFromSuperview()
                head.addSubview(control.view)
                placed.append(control.view.centerYAnchor.constraint(
                    equalTo: head.topAnchor, constant: Layout.titlebarHeight / 2))
            }
            for control in [help, toggle, close] {
                placed += [
                    control.view.widthAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
                    control.view.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
                ]
            }
            placed += [
                check.view.widthAnchor.constraint(equalToConstant: FoldedTaskHeader.width),
                check.view.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
                step.view.widthAnchor.constraint(equalToConstant: PaneStepper.width),
                step.view.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
                step.view.trailingAnchor.constraint(
                    equalTo: toggle.view.leadingAnchor, constant: -Layout.buttonGap / 2),
            ]
            let gap = Layout.toolbarSpacing
            let right = help.view.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -gap)
            trailing = (right, head)
            let lead = check.view.leadingAnchor.constraint(equalTo: head.trailingAnchor, constant: -gap)
            checkLead = lead
            placed.append(lead)
            placed += [
                close.view.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -gap),
                toggle.view.trailingAnchor.constraint(
                    equalTo: close.view.leadingAnchor,
                    constant: -Layout.buttonGap
                ),
                right,
            ]
            keepHead()
        } else {
                split.view.additionalSafeAreaInsets.top = 0
            let pad = Layout.toolbarSpacing / 2
            let panePad = Layout.buttonGap / 2
            for control in [help, toggle, close, check, step] {
                control.view.removeFromSuperview()
                control.holder.addSubview(control.view)
                // The toolbar hosts narrow only the pads that face inside
                // the pane's toggle/close pair; returning from full screen
                // must put exactly those pads back.
                let leading = control.view === step.view ? 0 : control.view === close.view ? panePad : pad
                let trailing = control.view === step.view ? 0 : control.view === toggle.view ? panePad : pad
                placed += [
                    control.view.topAnchor.constraint(equalTo: control.holder.topAnchor),
                    control.view.bottomAnchor.constraint(equalTo: control.holder.bottomAnchor),
                    control.view.leadingAnchor.constraint(equalTo: control.holder.leadingAnchor, constant: leading),
                    control.holder.trailingAnchor.constraint(equalTo: control.view.trailingAnchor, constant: trailing),
                ]
            }
        }
        NSLayoutConstraint.activate(placed)
        tabs(head, full)
        followPane()
    }

    /// The page keeps the bar's height at its head, whatever the system's own
    /// title bar takes of it on the way in and out.
    private func keepHead() {
        guard full, let window, let split, let content = window.contentView else { return }
        let taken = max(0, content.frame.height - window.contentLayoutRect.maxY)
        split.view.additionalSafeAreaInsets.top = max(0, Layout.titlebarHeight - taken)
    }

    func windowDidResize(_ notification: Notification) { keepHead() }

    /// With the pane shut or empty there is nothing to step through.
    private func stepHidden(_ shut: Bool) {
        step.view.alphaValue = shut ? 0 : 1
    }

    /// «?» stands by the pane's edge, its own buttons only with it.
    private func followPane() {
        guard full, let split, let pane = split.splitViewItems.last else {
            toggle.view.isHidden = false
            close.view.isHidden = false
            check.view.isHidden = false
            stepHidden(false)
            return
        }
        toggle.view.isHidden = pane.isCollapsed
        close.view.isHidden = pane.isCollapsed
        let width = pane.isCollapsed ? 0 : pane.viewController.view.frame.width
        trailing?.help.constant = -width - Layout.toolbarSpacing
        check.view.isHidden = pane.isCollapsed
        stepHidden(pane.isCollapsed)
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

import AppKit
import QuartzCore
import CherryUI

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
    /// Stands the tabs and the badge in the given head: full screen or not,
    /// and whether the lights take their room.
    private let tabs: (NSView, Bool, Bool) -> Void
    private var collapseWatch: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var full = false
    private let lights = TrafficLights()
    /// The system's own buttons, captured before the replicas enter the
    /// window. In full screen `standardWindowButton` otherwise finds our
    /// replicas instead: the originals have been re-parented into the
    /// system's slide-over window, while the replicas are the buttons still
    /// standing in the main window.
    private var systemLights: [NSButton] = []
    private var lightsVisible = true
    private var stripOpen = false
    private var stripTimer: Timer?

    init(
        window: NSWindow, split: NSSplitViewController, inspectorItem: NSSplitViewItem,
        archive: NSView, toggle: NSView, close: NSView, check: NSView, step: NSView,
        tabs: @escaping (NSView, Bool, Bool) -> Void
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
        systemLights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
            window.standardWindowButton($0)
        }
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
        head.addSubview(lights, positioned: .above, relativeTo: nil)
        lights.translatesAutoresizingMaskIntoConstraints = false
        placed += [
            lights.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: Layout.trafficLightLeft + 1),
            lights.centerYAnchor.constraint(equalTo: head.topAnchor, constant: Layout.trafficLightCenterY),
            lights.widthAnchor.constraint(equalToConstant: TrafficLights.width),
            lights.heightAnchor.constraint(equalToConstant: Layout.trafficLightSize),
        ]
        NSLayoutConstraint.activate(placed)
        followPane(animated: false)
        parkSystemLights()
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

    func windowWillEnterFullScreen(_ notification: Notification) {
        set(full: true)
        presentLights(false, animated: true)
    }

    // Only the tabs give the lights their room on the way out; the rest
    // waits for the window to arrive.
    func windowWillExitFullScreen(_ notification: Notification) {
        stripOpen = false
        presentLights(true, animated: true)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        set(full: false)
        presentLights(true, animated: true)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        bareStrip()
        keepHead()
        startStripWatch()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        stopStripWatch()
        set(full: false)
        presentLights(true, animated: false)
        parkSystemLights()
    }

    /// Nothing to restore by hand any more — the system slides the bar back
    /// itself; the hook stays so the way out still goes through one place.
    func willLeave() {
        keepHead()
    }

    /// Full screen: the system's bar (empty, with the lights) hides and
    /// slides over on hover as the system means it to; the window's own
    /// controls, tabs and page keep the windowed geometry either way.
    func set(full: Bool) {
        guard full != self.full, let split else { return }
        self.full = full
        // The bar's visibility is never touched by hand: `.autoHideToolbar`
        // slides it — lights and all — with the system's own animation, so
        // they never pop in or out at the transition's cuts (owner 2026-12-25).
        if !full { split.view.additionalSafeAreaInsets.top = 0 }
        for centerY in centerYs { centerY.constant = Layout.titlebarHeight / 2 }
        keepHead()
    }

    /// The system's slide-over is only a shell for the real buttons now:
    /// those are parked away, and the shell itself neither draws nor takes
    /// clicks. The visible lights are the window's own replicas.
    private func bareStrip() {
        for strip in NSApp.windows where String(describing: type(of: strip)).contains("ToolbarFullScreen") {
            strip.ignoresMouseEvents = true
            strip.alphaValue = 0
            // The system may restore the window's alpha while it slides the
            // shell in. Keep its contents empty too, so a restored shell is
            // still only transparent geometry rather than a duplicate row of
            // lights travelling over our replicas.
            strip.contentView?.alphaValue = 0
            for view in strip.contentView?.subviews ?? [] { view.alphaValue = 0 }
        }
        parkSystemLights()
    }

    /// The real buttons stay in the window only so the system has somewhere
    /// to put them; Radian's way is to park them far outside and use real
    /// standalone buttons as the visible ones. Alpha is belt and braces: a
    /// system relayout may undo the frame, it does not undo the alpha.
    private func parkSystemLights() {
        for button in systemLights {
            button.alphaValue = 0
            guard button.frame.origin.x > -9_000 else { continue }
            button.frame.origin.x -= 10_000
        }
    }

    /// While the window is fullscreen, watch the system's slide-over shell:
    /// macOS decides when that shell opens and closes, and our lights follow
    /// those same edges.
    private func startStripWatch() {
        stopStripWatch()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followStrip() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stripTimer = timer
    }

    private func stopStripWatch() {
        stripTimer?.invalidate()
        stripTimer = nil
        stripOpen = false
    }

    /// Follow the system's own trigger rather than a hand-drawn hover zone:
    /// the real slide-over shell still moves exactly when macOS decides the
    /// fullscreen controls should exist. Its geometry is the trigger; the
    /// shell itself is only made invisible and click-through above.
    private func followStrip() {
        guard full, let window else { return }
        parkSystemLights()
        bareStrip()
        guard let strip = NSApp.windows.first(where: {
            String(describing: type(of: $0)).contains("ToolbarFullScreen")
                && abs($0.frame.width - window.frame.width) < 1
        }) else { return }
        // Hidden, the shell parks with its bottom exactly at the main
        // fullscreen window's top. The first point of downward travel is the
        // system's own "open" edge; returning to that parked position is its
        // "close" edge, with no cursor geometry of our own in between.
        let open = strip.frame.minY < window.frame.maxY - 1
        guard open != stripOpen else { return }
        stripOpen = open
        presentLights(open, animated: true)
    }

    /// The lights and the tabs are one change of state: the lights cascade in
    /// or out, the tab row glides into or out of their room by the same law
    /// the update badge already uses.
    private func presentLights(_ visible: Bool, animated: Bool) {
        guard visible != lightsVisible else { return }
        lightsVisible = visible
        lights.set(visible: visible, animated: animated)
        guard let head = window?.contentView?.superview else { return }
        tabs(head, full, visible)
    }

    /// The page keeps the bar's height at its head, whatever the system's own
    /// title bar takes of it on the way in and out.
    private func keepHead() {
        guard full, let window, let split, let content = window.contentView else { return }
        let taken = max(0, content.frame.height - window.contentLayoutRect.maxY)
        split.view.additionalSafeAreaInsets.top = max(0, Layout.titlebarHeight - taken)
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

/// Real system window buttons living outside the system's titlebar, exactly
/// as Radian makes them: `NSWindow` itself manufactures the three theme
/// widgets, their actions still go to the window, and the group only restores
/// the glyphs' group-hover behaviour.
private final class TrafficLights: NSView {
    static let width = Layout.trafficLightSize * 3 + Layout.trafficLightGap * 2
    private let buttons: [NSButton]
    private var tracking: NSTrackingArea?
    private var pointerInside = false
    private var generation = 0

    override init(frame frameRect: NSRect) {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        buttons = [.closeButton, .miniaturizeButton, .zoomButton].compactMap {
            NSWindow.standardWindowButton($0, for: style)
        }
        super.init(frame: frameRect)
        wantsLayer = true
        for (index, button) in buttons.enumerated() {
            button.wantsLayer = true
            button.frame = NSRect(
                x: CGFloat(index) * (Layout.trafficLightSize + Layout.trafficLightGap),
                y: 0, width: Layout.trafficLightSize, height: Layout.trafficLightSize)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for button in buttons { button.target = window }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let tracking = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(tracking)
        self.tracking = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerInside = true
        for button in buttons { button.needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerInside = false
        for button in buttons { button.needsDisplay = true }
    }

    /// The theme widgets ask their owner view through this exact private
    /// selector whether the pointer is inside the whole lights group. Radian
    /// implements the same contract on its container; it is a query, not a
    /// setter on the buttons.
    @objc(_mouseInGroup:)
    private func mouseInGroup(_ sender: Any?) -> Bool { pointerInside }

    /// Radian scales about the buttons' centres even though their layers keep
    /// the usual lower-left anchor: its binary measures that anchor and adds
    /// the missing half-size translation into the collapsed transform.
    private func centeredCollapse(for layer: CALayer) -> CATransform3D {
        let scale = CATransform3DMakeScale(0.5, 0.5, 1)
        let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let y = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        return CATransform3DTranslate(scale, x, y, 0)
    }

    /// Radian's transition, recovered from its binary: opacity and a centred
    /// 0.5 scale share a 0.25 s perceptual spring without bounce; close,
    /// minimise and zoom are 40 ms apart. Hiding runs zoom-first at once;
    /// showing runs close-first after a 150 ms road-clearing pause unless an
    /// old transition is being interrupted.
    func set(visible: Bool, animated: Bool) {
        generation += 1
        let generation = self.generation
        if visible { isHidden = false }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animated = animated && !reduceMotion
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, !visible else { return }
                self.isHidden = true
                for button in self.buttons {
                    button.layer?.removeAnimation(forKey: "radian.trafficLight.opacity")
                    button.layer?.removeAnimation(forKey: "radian.trafficLight.transform")
                }
            }
        }
        for (index, button) in buttons.enumerated() {
            guard let layer = button.layer else { continue }
            let hadAnimation = layer.animation(forKey: "radian.trafficLight.opacity") != nil
                || layer.animation(forKey: "radian.trafficLight.transform") != nil
            let presentation = hadAnimation ? layer.presentation() : nil
            // Without a transition in flight the start is the opposite end:
            // the completed hidden state is not necessarily readable from the
            // model layer, which Radian keeps visible underneath.
            let collapsed = centeredCollapse(for: layer)
            let fromOpacity = presentation?.opacity ?? (visible ? 0 : 1)
            let fromTransform = presentation?.transform ?? (visible ? collapsed : CATransform3DIdentity)
            layer.removeAnimation(forKey: "radian.trafficLight.opacity")
            layer.removeAnimation(forKey: "radian.trafficLight.transform")
            // The model layer stays shown; the hidden state is held by its
            // animation, exactly as in Radian. That is why showing never snaps.
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            let order = visible ? index : buttons.count - 1 - index
            // The 150 ms is an appear delay, as its defaults key says: hiding
            // starts at once, while the neighbours are still sliding over the
            // lights; showing first gives the neighbours time to clear the
            // road, then cascades close-first.
            let base = visible ? 0.15 : 0
            let delay = animated && !hadAnimation ? base + Double(order) * 0.04 : 0
            let opacityTarget: Float = visible ? 1 : 0
            let transformTarget = visible ? CATransform3DIdentity : collapsed
            if !animated {
                layer.opacity = opacityTarget
                layer.transform = transformTarget
                continue
            }
            let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delay

            let opacity = CASpringAnimation(perceptualDuration: 0.25, bounce: 0)
            opacity.keyPath = "opacity"
            opacity.duration = opacity.settlingDuration
            opacity.fromValue = fromOpacity
            opacity.toValue = opacityTarget
            opacity.beginTime = begin
            opacity.fillMode = .both
            opacity.isRemovedOnCompletion = visible
            layer.add(opacity, forKey: "radian.trafficLight.opacity")

            let transform = CASpringAnimation(perceptualDuration: 0.25, bounce: 0)
            transform.keyPath = "transform"
            transform.duration = transform.settlingDuration
            transform.fromValue = NSValue(caTransform3D: fromTransform)
            transform.toValue = NSValue(caTransform3D: transformTarget)
            transform.beginTime = begin
            transform.fillMode = .both
            transform.isRemovedOnCompletion = visible
            layer.add(transform, forKey: "radian.trafficLight.transform")
        }
        CATransaction.commit()
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

/// Every way out of full screen (the green light, ⌃⌘F, Esc) goes through here.
final class MainWindow: NSWindow {
    override func toggleFullScreen(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { (delegate as? FullScreenChrome)?.willLeave() }
        super.toggleFullScreen(sender)
    }
}

import AppKit
import QuartzCore

/// The glass popover of v1 (`crates/yatt-macos/src/glassmenu.rs`), ported
/// one to one for the custom-content path (the durations picker opens
/// through `GlassMenu.custom` in v1, centred under its trigger).
@MainActor
final class GlassMenu {
    /// The menu's own round: half the avatar's 36 pt (v1 RADIUS).
    static let radius: CGFloat = 18
    /// v1 MIN_RADIUS — the selector's minimum round.
    static let minRadius: CGFloat = 8
    /// From the anchor's bottom to the menu's top (v1 GAP).
    static let gap: CGFloat = 6
    /// Room round the glass in its panel, so the glass's shadow is never cut
    /// square by the panel's edge (v1 MARGIN).
    static let margin: CGFloat = 30
    /// The scale it shrinks into its corner to (v1 CLOSED_SCALE).
    private static let closedScale: Double = 0.35

    /// A borderless panel that still takes the keyboard (v1 KeyPanel).
    final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }

        /// Glass goes flat in a window without the keys; the «/» menu never
        /// takes them and must look live all the same (private AppKit).
        var looksKey = false
        @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { looksKey || isKeyWindow }
        @objc(_hasKeyAppearance) func hasKeyAppearance() -> Bool { looksKey || isKeyWindow }
    }

    /// A plate/wash view (v1 ConcentricView): the fill is drawn in a rounded
    /// path so the dynamic color follows the appearance at draw time, and —
    /// as v1 does — the view overrides the macOS 27 corner-configuration
    /// getter with container-concentric corners (only bites where a corner
    /// of the view sits at the popover glass's corner).
    final class ConcentricView: NSView {
        var fill: NSColor = .clear

        private let cornerRadius: CGFloat

        init(cornerRadius: CGFloat) {
            self.cornerRadius = cornerRadius
            super.init(frame: .zero)
            layerContentsRedrawPolicy = .duringViewResize
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        @available(macOS 27.0, *)
        override var cornerConfiguration: NSViewCornerConfiguration? {
            NSViewCornerConfiguration.corners(
                radius: NSViewCornerRadius.containerConcentric(GlassMenu.minRadius)
            )
        }

        override func draw(_ dirtyRect: NSRect) {
            NSBezierPath.smooth(bounds, radius: cornerRadius).setClip()
            fill.setFill()
            bounds.fill()
        }
    }

    /// A tiny holder for the shared open flag the shut animation reads.
    private final class FlagBox {
        var value = false
    }

    private let panel: KeyPanel
    /// The glass; its layer carries the scale and the fade.
    private let holder: NSView
    private let glass: NSView
    /// The custom content inside the glass, when there is any.
    private(set) weak var content: NSView?
    /// The edge the menu hangs from: it keeps it when the content resizes.
    private var openedUp = false
    /// The state the menu is animating to.
    private var open = false
    /// The same, shared with the shut animation's completion.
    private let openFlag = FlagBox()
    /// The anchor on screen: a click on it is its own action's, not "elsewhere".
    /// Told when the menu opens or starts to shut.
    var onToggle: ((Bool) -> Void)?
    private var anchorRect = NSRect.zero
    /// The trigger's centre in the glass's coordinates: what it grows from.
    private var pivot = NSPoint.zero
    private var monitor: Any?
    private var motion: Animated?
    private let clock = DisplayClock()
    /// Tokens of the app-wide observers (kept the menu's whole life; each
    /// handler checks whether the menu is open, so they no-op otherwise).
    // nonisolated: the tokens die with the menu (removal is thread-safe).
    nonisolated(unsafe) private var centerObservers: [NSObjectProtocol] = []
    /// Tokens of the host-window observers (installed per open, removed per
    /// close, so a shut menu watches nothing).
    nonisolated(unsafe) private var hostObservers: [NSObjectProtocol] = []

    /// A popover of the same glass and motion around arbitrary `content`
    /// (`width`×`height`), centred under its trigger (v1 `GlassMenu.custom`).
    /// `headroom` is how much the content may grow while open: the panel
    /// is that much taller from the start, so only the glass moves — a
    /// window resized at every step trembles.
    private let headroom: CGFloat
    /// `false` leaves the keyboard where it is (the «/» menu under typing).
    var takesKeys = true {
        didSet {
            panel.becomesKeyOnlyIfNeeded = !takesKeys
            panel.looksKey = !takesKeys
        }
    }

    init(content: NSView, width: CGFloat, height: CGFloat, headroom: CGFloat = 0) {
        self.headroom = headroom
        // The menu's own panel: no arrow, the system's glass rounded 18.
        panel = KeyPanel(
            contentRect: NSRect(
                x: 0, y: 0, width: width + GlassMenu.margin * 2,
                height: height + headroom + GlassMenu.margin * 2
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The window's own shadow is square (drawn round the panel, not the
        // glass); the glass casts its own.
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.isRestorable = false
        panel.orderOut(nil)

        let frame = NSRect(x: GlassMenu.margin, y: GlassMenu.margin, width: width, height: height)
        let glass = NSGlassEffectView(frame: frame)
        glass.cornerRadius = GlassMenu.radius
        if glass.responds(to: NSSelectorFromString("setUseReducedShadowRadius:")) {
            glass.setValue(true, forKey: "useReducedShadowRadius")
        }
        glass.contentView = content
        holder = glass
        self.glass = glass
        self.content = content

        let contentView = NSView(
            frame: NSRect(
                x: 0, y: 0, width: width + GlassMenu.margin * 2,
                height: height + headroom + GlassMenu.margin * 2
            )
        )
        contentView.addSubview(glass)
        panel.contentView = contentView

        // Warm the motion up at shut state, as v1 does at assemble.
        _ = motionValue()
        panel.orderOut(nil)
        // The shuts a transient NSPopover also does but the v1 monitor does
        // not cover (v1 relied on `hidesOnDeactivate` alone, which only hid
        // the panel and left the monitor and the open flag behind).
        addLifetimeObservers()
    }

    /// The one state the menu animates to: open or shut. Each change runs
    /// from wherever the menu is now (its presented scale and opacity), on
    /// a spring, so quick clicks turn it round mid-way instead of restarting.
    private func motionValue() -> Animated {
        if let motion { return motion }
        holder.wantsLayer = true
        let animated = Animated(clock: clock, law: DirectionalLaw(up: Motion.normal.bouncy2, down: Motion.fast.eased, split: 0.5), x: 0) { [weak self] p in
            guard let self, let layer = self.holder.layer else { return }
            let s = Self.closedScale + (1.0 - Self.closedScale) * p
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Scale about the trigger's edge, wherever AppKit keeps the
            // layer's anchor (view and layer share coordinates).
            let b = self.holder.bounds.size
            let ap = layer.anchorPoint
            let pv = self.pivot
            let dx = CGFloat(pv.x) - CGFloat(ap.x) * b.width
            let dy = CGFloat(pv.y) - CGFloat(ap.y) * b.height
            var t = CATransform3DMakeTranslation(dx, dy, 0)
            t = CATransform3DScale(t, s, s, 1)
            t = CATransform3DTranslate(t, -dx, -dy, 0)
            layer.transform = t
            layer.opacity = Float(max(0.0, min(1.0, p)))
            CATransaction.commit()
        }
        motion = animated
        return animated
    }

    private func setOpen(_ open: Bool) {
        guard self.open != open else { return }
        self.open = open
        onToggle?(open)
        let motion = motionValue()
        if open {
            panel.alphaValue = 1.0
            if takesKeys { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
        }
        var done: (() -> Void)?
        if !open {
            // Held until the shut lands: an owner may drop the menu (a new
            // one opening) mid-fade, which left its panel half-seen for good.
            done = { [self] in
                guard !self.openFlag.value else { return }
                if let parent = self.panel.parent {
                    parent.removeChildWindow(self.panel)
                }
                self.panel.orderOut(nil)
            }
        }
        motion.to(open ? 1.0 : 0.0, done: done)
    }

    /// Shuts the menu. A no-op when it is not open, so a second close —
    /// from Esc and a resign in the same moment — removes nothing twice.
    func close() {
        guard open else { return }
        unwatchHost()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        openFlag.value = false
        setOpen(false)
    }

    /// Whether the menu is open or animating shut.
    var isOpen: Bool { open }

    /// Opens centred under `anchor` (growing out of its edge), kept inside the
    /// window, or shuts
    /// it if open (v1 `toggle` with Align::Center).
    func toggle(anchor: NSView) {
        if open {
            close()
            return
        }
        guard let win = anchor.window else { return }
        let r = win.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        anchorRect = r
        // Near the bottom of the screen or window it opens upwards.
        let up = r.minY - GlassMenu.gap - holder.frame.height < win.frame.minY
        openedUp = up
        // The headroom lies on the side the menu grows to.
        holder.setFrameOrigin(NSPoint(x: GlassMenu.margin, y: GlassMenu.margin + (up ? 0 : headroom)))
        // Placed only when it is not on screen (mid-way out it stays put).
        if !panel.isVisible {
            let size = panel.frame.size
            // Never past the window's sides (the pill stands at its right,
            // owner 2026-12-20); the margin around the menu may hang out.
            let inset: CGFloat = 8
            let x = min(
                max(r.midX - size.width / 2.0, win.frame.minX + inset - GlassMenu.margin),
                win.frame.maxX - inset + GlassMenu.margin - size.width
            )
            panel.setFrameOrigin(
                NSPoint(x: x, y: up
                    ? r.maxY + GlassMenu.gap - GlassMenu.margin
                    : r.origin.y - GlassMenu.gap - size.height + GlassMenu.margin)
            )
        }
        // It zooms to the edge it is aligned with: centred under the trigger,
        // growing out of its middle-top (v1: pivot = holder's top centre).
        let under = r.midX - panel.frame.minX - GlassMenu.margin
        pivot = NSPoint(
            x: min(max(under, GlassMenu.radius), holder.bounds.width - GlassMenu.radius),
            y: holder.isFlipped != up ? 0 : holder.bounds.height
        )
        openFlag.value = true
        if panel.parent == nil {
            win.addChildWindow(panel, ordered: .above)
            // AppKit resets a child window's level to its parent's; the
            // popover floats at the pop-up level regardless (v1's level).
            panel.level = .popUpMenu
        }
        setOpen(true)
        addMonitor()
        watchHost(win)
    }

    /// Opens at `anchor`'s side, so it covers no neighbour: left of it where
    /// the screen has room, else right. `previous`, still on screen, hands
    /// over its place: the menu travels from there, as the onboarding's
    /// popover does (owner 2026-12-22).
    func toggle(beside anchor: NSView, after previous: GlassMenu?) {
        if open {
            close()
            return
        }
        guard let win = anchor.window else { return }
        let r = win.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        anchorRect = r
        openedUp = false
        holder.setFrameOrigin(NSPoint(x: GlassMenu.margin, y: GlassMenu.margin + headroom))
        let glassSize = holder.frame.size
        let screen = win.screen?.visibleFrame ?? win.frame
        let left = r.minX - GlassMenu.gap - glassSize.width >= screen.minX + 8
        let x = left ? r.minX - GlassMenu.gap - glassSize.width : r.maxX + GlassMenu.gap
        // Level with the row's head, never under the screen's foot.
        let top = max(r.maxY, screen.minY + 8 + glassSize.height)
        let height = panel.frame.height
        let target = NSPoint(x: x - GlassMenu.margin, y: top + GlassMenu.margin - height)
        // It grows out of the side that faces the row.
        let up = glassSize.height - (top - r.midY)
        pivot = NSPoint(x: left ? glassSize.width : 0, y: holder.isFlipped ? glassSize.height - up : up)
        let from = previous.flatMap { $0.panel.isVisible ? $0.panel.frame : nil }
        panel.setFrameOrigin(from.map { NSPoint(x: $0.minX, y: $0.maxY - height) } ?? target)
        openFlag.value = true
        win.addChildWindow(panel, ordered: .above)
        panel.level = .popUpMenu
        if from != nil {
            previous?.dismiss()
            motionValue().set(1)
        }
        setOpen(true)
        addMonitor()
        watchHost(win)
        guard from != nil else { return }
        Glide.value(
            self, "x", from: panel.frame.minX, to: target.x, law: Motion.slow.eased,
            apply: { [weak self] x in
                guard let self else { return }
                panel.setFrameOrigin(NSPoint(x: x, y: panel.frame.minY))
            }
        )
        Glide.value(
            self, "top", from: panel.frame.maxY, to: top + GlassMenu.margin, law: Motion.slow.eased,
            apply: { [weak self] top in
                guard let self else { return }
                panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
            }
        )
    }

    /// Gone at once: another menu has taken its place.
    private func dismiss() {
        close()
        motionValue().set(0)
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Opens hanging from `rect` (screen coordinates), its left edge on the
    /// rect's: a menu at the text's caret.
    func open(at rect: NSRect, in win: NSWindow) {
        anchorRect = .zero
        let below = win.screen?.visibleFrame.minY ?? win.frame.minY
        let up = rect.minY - GlassMenu.gap - holder.frame.height < below
        openedUp = up
        holder.setFrameOrigin(NSPoint(x: GlassMenu.margin, y: GlassMenu.margin + (up ? 0 : headroom)))
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: rect.minX - GlassMenu.margin,
            y: up ? rect.maxY + GlassMenu.gap - GlassMenu.margin
                : rect.minY - GlassMenu.gap - size.height + GlassMenu.margin
        ))
        pivot = NSPoint(x: GlassMenu.radius, y: holder.isFlipped != up ? 0 : holder.bounds.height)
        openFlag.value = true
        if panel.parent == nil {
            win.addChildWindow(panel, ordered: .above)
            panel.level = .popUpMenu
        }
        setOpen(true)
        addMonitor()
        watchHost(win)
    }

    /// Grows or shrinks the open menu to `size`, keeping the edge it hangs
    /// from (owner 2026-12-18: the agent's info plate leaves while the menu
    /// stands). A no-op on a shut menu.
    func resize(to size: NSSize) {
        // Called at every step of the content's own shrink animation, so
        // there is no dead band: each tick moves the glass.
        guard open else { return }
        var frame = panel.frame
        // Past the headroom the panel grows too, keeping the edge it hangs
        // from.
        let needed = size.height + Self.margin * 2
        if needed > frame.height {
            let top = frame.maxY
            frame.size.height = needed
            frame.origin.y = openedUp ? frame.origin.y : top - needed
            panel.setFrame(frame, display: true)
        }
        glass.frame = NSRect(
            x: Self.margin, y: openedUp ? Self.margin : frame.height - Self.margin - size.height,
            width: size.width, height: size.height
        )
        content?.frame = NSRect(origin: .zero, size: size)
    }

    /// App-wide shuts of a transient NSPopover: the app resigning active
    /// (⌘Tab, hide, another app taking focus) and another window of this
    /// app taking key (⌘`, a click in a sibling window — a click is already
    /// covered by the event monitor, this catches the keyboard paths too).
    /// Installed once, for the menu's whole life: each fires only while the
    /// menu is open, and the panel taking key over its host is ignored, so
    /// the popover does not shut itself on its own open (the host resigning
    /// key to the panel posts no become-key of a foreign window).
    /// A plain box the strict concurrency checker trusts to carry a
    /// main-thread-only notification into the main actor (the observer
    /// runs on the main queue, so the crossing is only on paper).
    private struct MainThreadBox<T>: @unchecked Sendable {
        let value: T
    }

    private func addLifetimeObservers() {
        let center = NotificationCenter.default
        centerObservers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        centerObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let note = MainThreadBox(value: note)
            MainActor.assumeIsolated {
                guard let self, self.open, let window = note.value.object as? NSWindow,
                        window !== self.panel,
                        // A click in the host is the monitor's to judge: closing
                        // here would let the chevron open it again at once.
                        window !== self.panel.parent else { return }
                self.close()
            }
        })
    }

    /// The host window going away shuts the popover, as a native one does:
    /// the host closing or miniaturising (its children hide with it).
    private func watchHost(_ host: NSWindow) {
        unwatchHost()
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            hostObservers.append(center.addObserver(
                forName: name, object: host, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
    }

    private func unwatchHost() {
        let center = NotificationCenter.default
        for token in hostObservers {
            center.removeObserver(token)
        }
        hostObservers.removeAll()
    }

    deinit {
        let center = NotificationCenter.default
        for token in centerObservers {
            center.removeObserver(token)
        }
        for token in hostObservers {
            center.removeObserver(token)
        }
    }

    /// A click elsewhere or Esc shuts it (v1's local event monitor).
    private func addMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self else { return event }
            // The margin round the glass is not the menu.
            let p = event.locationInWindow
            let onGlass = self.glass.frame.contains(p)
            let mine = (event.window === self.panel) && onGlass
            let esc = event.type == .keyDown && event.keyCode == 53
            let onAnchor: Bool = {
                guard let w = event.window else { return false }
                let r = self.anchorRect
                let sp = w.convertPoint(toScreen: p)
                return sp.x >= r.minX && sp.x <= r.maxX && sp.y >= r.minY && sp.y <= r.maxY
            }()
            if esc || (!mine && !onAnchor && event.type != .keyDown) {
                self.close()
                if esc {
                    return nil
                }
            }
            return event
        }
    }
}

import AppKit
import YattUI

/// The space a swipe would open.
struct SwipeTarget {
    let icon: String
    let color: NSColor
}

/// The board's sideways scroll. Pulled well past its end it turns to the next
/// space, as two fingers go back in a browser, only with more of a pull
/// (owner 2026-12-13).
final class SwipeScrollView: NSScrollView {
    /// The neighbour forward or back, if there is one.
    var target: ((Bool) -> SwipeTarget?)?
    var turn: ((Bool) -> Void)?
    /// Settings → General; on unless switched off.
    static let key = "yatt.swipeSpaces"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// How far past the end it takes.
    static let pull: CGFloat = 300

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = PinnedClipView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var over: CGFloat = 0
    private var armed = false
    private var sign = SwipeSign()
    private var watch: [Any] = []

    /// A click, a key or another app in the middle of a pull takes the
    /// gesture's end away from us: the pull is off, not left hanging.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch.forEach { NotificationCenter.default.removeObserver($0) }
        watch = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let window else { return }
        traceMoves()
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            if let self {
                ScrollTrace.note("press type=\(event.type.rawValue) over=\(over) \(ScrollTrace.board(self))")
                for delay in [0.05, 0.15, 0.4, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        if let self { ScrollTrace.note("after +\(delay) \(ScrollTrace.board(self))") }
                    }
                }
            }
            self?.letGo(cancelled: true)
            return event
        }
        watch = [NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.letGo(cancelled: true) } }]
    }

    private var monitor: Any?
    private var pulled: CGFloat = 0

    /// How far the fingers had the board when they turned it, once.
    func takePulled() -> CGFloat {
        defer { pulled = 0 }
        return pulled
    }

    private var boundsObserver: NSObjectProtocol?

    /// Temporary: every sideways move of the board, and who asked for it.
    private func traceMoves() {
        guard boundsObserver == nil else { return }
        contentView.postsBoundsChangedNotifications = true
        var last: CGFloat = 0
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.contentView.bounds.minX != last else { return }
                last = self.contentView.bounds.minX
                let callers = Thread.callStackSymbols.dropFirst(3).prefix(24)
                    .map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ") }
                ScrollTrace.note("moved x=\(last) by \(callers.joined(separator: " < "))")
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        ScrollTrace.note("wheel phase=\(event.phase.rawValue) glide=\(event.momentumPhase.rawValue) "
            + "dx=\(event.scrollingDeltaX) over=\(over) \(ScrollTrace.board(self))")
        guard Self.enabled else { return super.scrollWheel(with: event) }
        // Only fingers on the pad pull: momentum and wheels scroll as ever.
        if event.phase.contains(.began) { over = 0 }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            letGo(cancelled: event.phase.contains(.cancelled))
            return super.scrollWheel(with: event)
        }
        let dx = event.scrollingDeltaX
        guard event.phase.contains(.changed), event.hasPreciseScrollingDeltas,
              over != 0 || abs(dx) > abs(event.scrollingDeltaY) * 1.5
        else { return super.scrollWheel(with: event) }
        let x = contentView.bounds.minX
        let end = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
        // Positive: fingers to the right, towards what stands before.
        let pulling = over != 0 || (dx > 0 && x <= 0.5) || (dx < 0 && x >= end - 0.5)
        guard pulling else { return super.scrollWheel(with: event) }
        let next = over + dx
        // Pulled back past the start: the scroll is its own again.
        over = over != 0 && next * over <= 0 ? 0 : next
        show()
    }

    private func show() {
        guard over != 0, let found = target?(over < 0) else {
            // Nothing that way: the board gives a little and no more.
            shift(over * 0.1)
            armed = false
            sign.removeFromSuperview()
            return
        }
        let part = min(abs(over) / Self.pull, 1)
        shift(over * 0.3)
        if sign.superview == nil { superview?.addSubview(sign, positioned: .above, relativeTo: self) }
        // It comes up out of a blur where it stands: sliding in from past
        // the edge, it showed through the pane's glass.
        let size = SwipeSign.size
        let appear = min(part / 0.3, 1)
        let inset: CGFloat = 16
        sign.stand(at: NSPoint(
            x: over > 0 ? frame.minX + inset : frame.maxX - inset - size, y: frame.midY - size / 2
        ))
        sign.show(found, part: part, appear: appear)
        if (part >= 1) != armed {
            armed = part >= 1
            NSHapticFeedbackManager.defaultPerformer.perform(armed ? .levelChange : .alignment, performanceTime: .now)
            if armed { sign.pop() }
        }
    }

    /// The fingers are off: turn, or spring back.
    func letGo(cancelled: Bool) {
        ScrollTrace.note("letGo over=\(over) armed=\(armed) cancelled=\(cancelled)")
        guard over != 0 else { return }
        let forward = over < 0
        let go = armed && !cancelled
        over = 0
        armed = false
        // A turn goes on from where the board was pulled to.
        pulled = go ? contentView.layer?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0 : 0
        shift(0, sprung: !go)
        dismiss()
        if go { turn?(forward) }
    }

    /// The sign leaves the way it came, together with the board's spring back.
    private func dismiss() {
        guard sign.superview != nil else { return }
        // The next pull gets a sign of its own.
        let leaving = sign
        sign = SwipeSign()
        leaving.leave()
    }

    private func shift(_ x: CGFloat, sprung: Bool = false) {
        contentView.wantsLayer = true
        guard let layer = contentView.layer else { return }
        let from = layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "back")
        layer.transform = CATransform3DMakeTranslation(x, 0, 0)
        CATransaction.commit()
        guard sprung else { return }
        let law = Motion.normal.eased
        let back = CASpringAnimation(keyPath: "transform.translation.x")
        back.fromValue = from
        back.toValue = 0
        back.mass = law.mass
        back.stiffness = law.stiffness
        back.damping = law.damping
        back.duration = back.settlingDuration
        layer.add(back, forKey: "back")
    }
}

/// Never past either side. The scroll view's rubber band moved the board
/// under the pull: every such move dropped the pull's shift for a frame (the
/// board shook), and what was left of the stretch was let out at the next
/// click, the page travelling on its own (owner 2026-12-14).
final class PinnedClipView: NSClipView {
    /// The board goes sideways for the fingers, the keys and a drag, never
    /// for a click: what a swipe left unfinished in the scroll view was let
    /// out by the next click (owner 2026-12-14).
    private func pinned(_ x: CGFloat) -> CGFloat {
        let end = max(0, (documentView?.frame.width ?? 0) - bounds.width)
        let within = min(max(x, 0), end)
        guard within != bounds.minX, bounds.minX >= 0, bounds.minX <= end, let event = NSApp?.currentEvent
        else { return within }
        switch event.type {
        case .scrollWheel, .keyDown, .keyUp, .leftMouseDragged: return within
        default:
            ScrollTrace.note("held x=\(bounds.minX) against \(x) after event \(event.type.rawValue)")
            return bounds.minX
        }
    }

    /// Back to the first column, whatever asked.
    func rewind() {
        super.setBoundsOrigin(NSPoint(x: 0, y: bounds.minY))
    }

    override func setBoundsOrigin(_ origin: NSPoint) {
        super.setBoundsOrigin(NSPoint(x: pinned(origin.x), y: origin.y))
    }

    override func scroll(to origin: NSPoint) {
        super.scroll(to: NSPoint(x: pinned(origin.x), y: origin.y))
    }

    override func translateOrigin(to translation: NSPoint) {
        super.translateOrigin(to: NSPoint(x: bounds.minX - pinned(bounds.minX - translation.x), y: translation.y))
    }
}

/// The sign at the board's edge, leading to the next space: a disc that
/// grows from its middle with the pull, its colour closing in from the rim
/// until it is solid; then the icon, not the disc, bounces (owner
/// 2026-12-13).
final class SwipeSign: NSView {
    static let size: CGFloat = 36
    /// Clear room round the disc: the blur was cut at the view's edge and
    /// the disc seemed to rise out of it.
    static let room: CGFloat = 24

    /// Puts the disc's corner at `corner`.
    func stand(at corner: NSPoint) {
        frame = NSRect(origin: corner, size: NSSize(width: Self.size, height: Self.size))
            .insetBy(dx: -Self.room, dy: -Self.room)
    }
    /// Disc and icon, drawn once at their size and scaled whole. Its own
    /// geometry never changes, so nothing is rasterized anew on the way.
    let face = SwipeFace(frame: NSRect(x: 0, y: 0, width: SwipeSign.size, height: SwipeSign.size))
    /// 0 is lost in the blur, 1 is there.
    private var appear: CGFloat = 0
    /// The swell at the trigger, over 1.
    private var swell: CGFloat = 1

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: frame.origin, size: NSSize(width: Self.size, height: Self.size))
            .insetBy(dx: -Self.room, dy: -Self.room))
        face.setFrameOrigin(NSPoint(x: Self.room, y: Self.room))
        face.wantsLayer = true
        addSubview(face)
        wantsLayer = true
        layerUsesCoreImageFilters = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ target: SwipeTarget, part: CGFloat, appear: CGFloat = 1) {
        self.appear = appear
        pose()
        face.target = target
        face.part = part
        face.redraw()
    }

    /// Armed: the disc pops lightly, its icon with it.
    func pop() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Up from where it is, then down on a spring: no jump to the top.
        let grow: (CGFloat) -> Void = { [weak self] in
            self?.swell = $0
            self?.pose()
        }
        Glide.value(self, "swell", from: swell, to: 1.22, law: Motion.fast.eased, apply: grow, done: { [weak self] in
            guard let self else { return }
            Glide.value(self, "swell", from: swell, to: 1, law: Motion.slow.bouncy1, apply: grow)
        })
        // The sign bounces layer by layer, the system's own.
        face.bounce()
    }

    /// Back into the blur, where it stands.
    func leave() {
        Glide.value(self, "appear", from: appear, to: 0, law: Motion.faster.eased, apply: { [self] in
            appear = max($0, 0)
            pose()
        }, done: { [self] in removeFromSuperview() })
    }

    /// Size, haze and presence, all from `appear` and the swell.
    private func pose() {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let layer = face.layer {
            // About the middle, wherever AppKit keeps the anchor.
            // Only the pop scales: it comes by the blur alone.
            let scale = still ? 1 : swell
            let dx = Self.size * (0.5 - layer.anchorPoint.x), dy = Self.size * (0.5 - layer.anchorPoint.y)
            var shape = CATransform3DMakeTranslation(dx, dy, 0)
            shape = CATransform3DScale(shape, scale, scale, 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DTranslate(shape, -dx, -dy, 0)
            CATransaction.commit()
        }
        alphaValue = appear
        let haze = still ? 0 : (1 - appear) * 8
        contentFilters = haze > 0.1
            ? [CIFilter(name: "CIGaussianBlur", parameters: ["inputRadius": haze])!] : []
    }
}

/// The disc of the sign: a ring that fills round, then closes in.
final class SwipeFace: NSView {
    var target = SwipeTarget(icon: "tray", color: .systemGray)
    var part: CGFloat = 0
    /// The sign as text, and in white over it, cut to what the colour covers.
    private let dark = NSImageView(), light = NSImageView()
    private let over = NSView()
    private let cut = CALayer()
    private var shownIcon = ""
    /// The disc under it all, and what the colour covers of it.
    private let plate = CAShapeLayer(), band = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        over.frame = bounds
        over.wantsLayer = true
        for view in [dark, light] {
            view.frame = bounds
            view.imageScaling = .scaleNone
        }
        addSubview(dark)
        over.addSubview(light)
        addSubview(over)
        cut.frame = bounds
        over.layer?.mask = cut
        wantsLayer = true
        plate.path = CGPath(ellipseIn: bounds, transform: nil)
        layer?.insertSublayer(plate, at: 0)
        layer?.insertSublayer(band, above: plate)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func bounce() {
        dark.addSymbolEffect(.bounce.byLayer)
        light.addSymbolEffect(.bounce.byLayer)
    }

    /// Where the ring has gone all the way round and starts to thicken.
    private static let round: CGFloat = 0.7

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    /// Puts the layers where the pull has got to.
    func redraw() {
        let radius = bounds.width / 2
        let middle = NSPoint(x: bounds.midX, y: bounds.midY)
        // First the doughnut fills round, its ends rounded, then it closes
        // in on the middle.
        let thin: CGFloat = 3.5
        let thick = thin + (radius - thin) * max(0, (part - Self.round) / (1 - Self.round))
        let sweep = 360 * min(part / Self.round, 1)
        // What the colour covers, as one shape: the icon over it is white.
        let ring = CGMutablePath()
        if part < 1 {
            let arc = CGMutablePath()
            arc.addArc(
                center: middle, radius: radius - thick / 2, startAngle: .pi / 2,
                endAngle: .pi / 2 - sweep * .pi / 180, clockwise: true
            )
            ring.addPath(arc.copy(strokingWithWidth: thick, lineCap: .round, lineJoin: .round, miterLimit: 1))
        } else {
            ring.addEllipse(in: bounds)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.fillColor = NSColor.windowBackgroundColor.cgColor
            band.fillColor = target.color.cgColor
        }
        band.path = ring
        // White on the colour; off it, where white would be lost, as text.
        // The change from one to the other is blurred, not cut.
        if shownIcon != target.icon {
            shownIcon = target.icon
            let look = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            for view in [dark, light] {
                view.image = NSImage(systemSymbolName: target.icon, accessibilityDescription: nil)?
                    .withSymbolConfiguration(look)
            }
            dark.contentTintColor = .labelColor
            light.contentTintColor = .white
        }
        cut.contents = Self.soft(ring, in: bounds)
    }

    /// `path` as a blurred mask: white where covered.
    private static func soft(_ path: CGPath, in rect: CGRect) -> CGImage? {
        let scale: CGFloat = 2, away: CGFloat = 1000
        guard let context = CGContext(
            data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // The shape stands out of sight and only its blurred shadow lands.
        context.setShadow(offset: CGSize(width: away * scale, height: 0), blur: 5 * scale,
                          color: CGColor(gray: 1, alpha: 1))
        context.translateBy(x: -away, y: 0)
        context.addPath(path)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillPath()
        return context.makeImage()
    }

}

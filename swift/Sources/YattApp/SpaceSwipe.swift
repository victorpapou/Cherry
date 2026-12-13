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
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            self?.letGo(cancelled: true)
            return event
        }
        watch = [NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.letGo(cancelled: true) } }]
    }

    private var monitor: Any?

    override func scrollWheel(with event: NSEvent) {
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
            shift(over == 0 ? 0 : (over > 0 ? 1 : -1) * min(abs(over) * 0.1, 16))
            armed = false
            sign.removeFromSuperview()
            return
        }
        let part = min(abs(over) / Self.pull, 1)
        shift((over > 0 ? 1 : -1) * min(abs(over) * 0.3, 56))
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
        guard over != 0 else { return }
        let forward = over < 0
        let go = armed && !cancelled
        over = 0
        armed = false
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
        face.needsDisplay = true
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

    /// Where the ring has gone all the way round and starts to thicken.
    private static let round: CGFloat = 0.7

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.width / 2
        let middle = NSPoint(x: bounds.midX, y: bounds.midY)
        func disc(_ r: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: middle.x - r, y: middle.y - r, width: 2 * r, height: 2 * r))
        }
        NSColor.windowBackgroundColor.setFill()
        disc(radius).fill()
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
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(target.color.cgColor)
        context.addPath(ring)
        context.fillPath()
        place(at: middle)
    }

    /// The sign is a hole of blurred glass: what lies under it shows through,
    /// frosted and turned dark on light, light on dark (owner 2026-12-13).
    private let sign = NSVisualEffectView()

    private func place(at middle: NSPoint) {
        let look = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        guard let image = NSImage(systemSymbolName: target.icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(look)
        else { return }
        if sign.superview == nil {
            sign.material = .hudWindow
            sign.blendingMode = .withinWindow
            sign.state = .active
            addSubview(sign)
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        sign.appearance = NSAppearance(named: dark ? .vibrantLight : .vibrantDark)
        // Centred by its ink, not its box: a chimney or a margin put it off.
        let ink = Self.ink(of: image)
        // A star's mass sits below its box's middle: lift by eye.
        let lift: CGFloat = target.icon == "star.fill" ? 0.5 : 0
        sign.maskImage = image
        sign.frame = NSRect(
            x: middle.x - ink.midX, y: middle.y - ink.midY + lift,
            width: image.size.width, height: image.size.height
        )
    }

    /// Where the drawn pixels of `image` are, in its own points.
    static func ink(of image: NSImage) -> CGRect {
        let scale: CGFloat = 4
        let wide = Int(ceil(image.size.width * scale)), high = Int(ceil(image.size.height * scale))
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        let whole = CGRect(origin: .zero, size: image.size)
        return pixels.withUnsafeMutableBytes { bytes -> CGRect in
            guard let context = CGContext(
                data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return whole }
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: whole)
            NSGraphicsContext.restoreGraphicsState()
            var left = wide, right = -1, top = high, bottom = -1
            for y in 0..<high {
                for x in 0..<wide where bytes[(y * wide + x) * 4 + 3] > 60 {
                    left = min(left, x); right = max(right, x)
                    top = min(top, y); bottom = max(bottom, y)
                }
            }
            guard right >= 0 else { return whole }
            // The bitmap's first row is the image's top.
            return CGRect(
                x: CGFloat(left) / scale, y: CGFloat(high - bottom - 1) / scale,
                width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale
            )
        }
    }
}

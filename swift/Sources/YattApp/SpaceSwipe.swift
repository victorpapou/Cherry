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
    static let pull: CGFloat = 140

    private var over: CGFloat = 0
    private var armed = false
    private var sign = SwipeSign()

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
        let size = SwipeSign.size
        let inset = -size + (size + 14) * min(part * 1.4, 1)
        sign.frame = NSRect(
            x: over > 0 ? frame.minX + inset : frame.maxX - inset - size,
            y: frame.midY - size / 2, width: size, height: size
        )
        sign.show(found, part: part)
        if (part >= 1) != armed {
            armed = part >= 1
            NSHapticFeedbackManager.defaultPerformer.perform(armed ? .levelChange : .alignment, performanceTime: .now)
            if armed { sign.bounce() }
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
        let leaving = sign
        // The next pull gets a sign of its own.
        sign = SwipeSign()
        let left = leaving.frame.midX < frame.midX
        let away = NSPoint(x: left ? frame.minX - leaving.frame.width : frame.maxX, y: leaving.frame.minY)
        Glide.origin(leaving, to: away, spring: Motion.normal.eased)
        Glide.alpha(leaving, to: 0, law: Motion.normal.eased) { leaving.removeFromSuperview() }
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
    private var target = SwipeTarget(icon: "tray", color: .systemGray)
    private var part: CGFloat = 0
    private let icon = NSImageView()
    private var shownIcon = ("", false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleNone
        addSubview(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ target: SwipeTarget, part: CGFloat) {
        self.target = target
        self.part = part
        let full = part >= 1
        icon.frame = bounds
        // Set only when it changes: a new image would cut the bounce short.
        if shownIcon != (target.icon, full) {
            shownIcon = (target.icon, full)
            let look = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
                .applying(.init(paletteColors: [full ? .white : .labelColor]))
            icon.image = NSImage(systemSymbolName: target.icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(look)
        }
        needsDisplay = true
    }

    func bounce() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        icon.addSymbolEffect(.bounce.up.byLayer, options: .nonRepeating)
    }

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
        // First the doughnut fills round, then it closes in on the middle.
        let thin: CGFloat = 3
        let thick = thin + (radius - thin) * max(0, (part - Self.round) / (1 - Self.round))
        let sweep = 360 * min(part / Self.round, 1)
        let ring = NSBezierPath()
        if thick >= radius {
            ring.append(disc(radius))
        } else {
            ring.appendArc(withCenter: middle, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
            ring.appendArc(
                withCenter: middle, radius: radius - thick, startAngle: 90 - sweep, endAngle: 90, clockwise: false
            )
            ring.close()
        }
        target.color.setFill()
        ring.fill()
    }
}

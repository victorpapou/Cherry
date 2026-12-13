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
    /// How far past the end it takes.
    static let pull: CGFloat = 140

    private var over: CGFloat = 0
    private var armed = false
    private var sign = SwipeSign()

    override func scrollWheel(with event: NSEvent) {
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
            if armed { sign.toss() }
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

/// The round sign at the board's edge: a ring filling with the pull around
/// the plate of the space it leads to; filled with its colour once armed.
final class SwipeSign: NSView {
    static let size: CGFloat = 52
    private var target = SwipeTarget(icon: "tray", color: .systemGray)
    private var part: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ target: SwipeTarget, part: CGFloat) {
        self.target = target
        self.part = part
        needsDisplay = true
    }

    /// Our own toss: up, a swell, and back down on the spring.
    func toss() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        guard let layer else { return }
        let dx = bounds.width * (0.5 - layer.anchorPoint.x), dy = bounds.height * (0.5 - layer.anchorPoint.y)
        func pose(_ lift: CGFloat, _ scale: CGFloat) -> NSValue {
            var t = CATransform3DMakeTranslation(dx, dy + lift, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            return NSValue(caTransform3D: CATransform3DTranslate(t, -dx, -dy, 0))
        }
        // The view is not flipped: up is positive.
        let jump = CAKeyframeAnimation(keyPath: "transform")
        jump.values = [pose(0, 1), pose(10, 1.18), pose(-2, 0.96), pose(0, 1)]
        jump.keyTimes = [0, 0.4, 0.75, 1]
        jump.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut), .init(name: .easeOut)]
        jump.duration = 0.4
        layer.add(jump, forKey: "toss")
    }

    override func draw(_ dirtyRect: NSRect) {
        let full = part >= 1
        let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        (full ? target.color : NSColor.windowBackgroundColor).setFill()
        disc.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        disc.stroke()
        if !full {
            let ring = NSBezierPath()
            ring.appendArc(
                withCenter: NSPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2 - 6,
                startAngle: 90, endAngle: 90 - 360 * part, clockwise: true
            )
            ring.lineWidth = 3
            ring.lineCapStyle = .round
            target.color.setStroke()
            ring.stroke()
        }
        let look = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            .applying(.init(paletteColors: [full ? .white : .secondaryLabelColor]))
        guard let glyph = NSImage(systemSymbolName: target.icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(look) else { return }
        glyph.draw(in: NSRect(
            x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2,
            width: glyph.size.width, height: glyph.size.height
        ))
    }
}

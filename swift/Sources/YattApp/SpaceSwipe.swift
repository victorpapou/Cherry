import AppKit
import YattUI

/// The space a swipe would open.
struct SwipeTarget {
    let icon: String
    let color: NSColor
}

/// The board's sideways scroll, rubber band and all the system's. Held well
/// past its end and let go, it turns to the next space, as two fingers go
/// back in a browser (owner 2026-12-13). Only the sign is our own; it rides
/// with the band, out and back.
final class SwipeScrollView: NSScrollView {
    /// The neighbour forward or back, if there is one.
    var target: ((Bool) -> SwipeTarget?)?
    var turn: ((Bool) -> Void)?

    /// How far the fingers go past the end before it turns.
    static let pull: CGFloat = 220

    private var fingers = false
    private var armed = false
    /// Finger travel past the end, and the band's stretch when let go.
    private var pulled: CGFloat = 0
    private var atStart = false
    private var atEnd = false
    private var stretch: CGFloat = 0
    private let sign = SwipeSign()
    private var watch: NSObjectProtocol?

    /// How far past an end: negative before the start, positive after the end.
    var overshoot: CGFloat {
        let x = contentView.bounds.minX
        let end = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
        return x < 0 ? x : max(0, x - end)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard watch == nil else { return }
        contentView.postsBoundsChangedNotifications = true
        watch = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil
        ) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) {
            fingers = true
            pulled = 0
            // A scroll across the board that runs into its end is not a pull:
            // it has to set off from there.
            let x = contentView.bounds.minX
            let end = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
            atStart = x <= 0.5
            atEnd = x >= end - 0.5
        }
        let go = event.phase.contains(.ended) && armed
        let over = overshoot
        let leaving = !event.phase.intersection([.ended, .cancelled]).isEmpty
        if leaving {
            fingers = false
            armed = false
            stretch = abs(over)
        }
        super.scrollWheel(with: event)
        if fingers, event.phase.contains(.changed) {
            count(event.scrollingDeltaX, event.scrollingDeltaY)
            follow()
        }
        if go, over != 0 { turn?(over > 0) }
    }

    /// Travel towards the far side of the end, taken back on the way back.
    private func count(_ dx: CGFloat, _ dy: CGFloat) {
        let over = overshoot
        guard over != 0, over > 0 ? atEnd : atStart else { return pulled = 0 }
        // Fingers to the left (negative) stretch the far end.
        let outward = over > 0 ? -dx : dx
        if abs(dx) > 2 * abs(dy) { pulled = max(0, pulled + outward) }
    }

    /// The sign comes out with the pull and goes home with the band.
    func follow() {
        let over = overshoot
        guard abs(over) > 0.5, let found = target?(over > 0) else {
            sign.removeFromSuperview()
            return
        }
        let part = min(pulled / Self.pull, 1)
        let held = fingers ? 1 : min(abs(over) / max(stretch, 0.5), 1)
        if sign.superview == nil {
            // Momentum hitting the end is not a pull: no sign for it.
            guard fingers else { return }
            superview?.addSubview(sign, positioned: .above, relativeTo: self)
        }
        let size = SwipeSign.size
        let inset = -size + (size + 14) * min(part * 1.4, 1) * held
        sign.frame = NSRect(
            x: over < 0 ? frame.minX + inset : frame.maxX - inset - size,
            y: frame.midY - size / 2, width: size, height: size
        )
        sign.show(found, part: part)
        if fingers, (part >= 1) != armed {
            armed = part >= 1
            NSHapticFeedbackManager.defaultPerformer.perform(armed ? .levelChange : .alignment, performanceTime: .now)
            if armed { sign.toss() }
        }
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

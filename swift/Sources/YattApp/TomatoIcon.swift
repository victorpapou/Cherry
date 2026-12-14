import AppKit

/// The menu bar's sign, one colour (a template image, owner 2026-12-14): a
/// tomato outline that fills up as the pomodoro goes, the filling gone
/// translucent on a pause — and the tomato as an alarm clock for the stopwatch.
// CUSTOM-VIEW: AppKit has no control for a progress disc inside an
// NSStatusItem — the sign is drawn into an NSImage.
enum TomatoIcon {
    /// `done` is how much of the phase has passed, `nil` at rest; `paused`
    /// 0…1 lets the filling show through; `scale` and `squash` are the swap
    /// between the two signs.
    static func image(alarm: Bool, done: Double?, paused: CGFloat, scale: CGFloat, squash: CGFloat) -> NSImage {
        // Room round the sign for the overshoot of its arrival.
        let size = NSSize(width: 22, height: 20)
        let image = NSImage(size: size, flipped: false) { _ in
            guard scale > 0.01, let context = NSGraphicsContext.current else { return true }
            let cg = context.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.scaleBy(x: scale * (1 + 0.08 * squash), y: scale * (1 - 0.14 * squash))
            cg.translateBy(x: -10, y: -9)
            // The sign wipes only its own ink.
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            if alarm { drawAlarm() } else { draw(done: done, paused: paused) }
            cg.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static let centre = NSPoint(x: 10, y: 6.8)

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

    /// The whole squat body: the leaves sit on its crown and take nothing out.
    private static var solid: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(10, 12.6))
        p.curve(to: pt(18.9, 7.1), controlPoint1: pt(15, 14.2), controlPoint2: pt(18.9, 11.6))
        p.curve(to: pt(10, 0.7), controlPoint1: pt(18.9, 2.9), controlPoint2: pt(15.2, 0.7))
        p.curve(to: pt(1.1, 7.1), controlPoint1: pt(4.8, 0.7), controlPoint2: pt(1.1, 2.9))
        p.curve(to: pt(10, 12.6), controlPoint1: pt(1.1, 11.6), controlPoint2: pt(5, 14.2))
        p.close()
        p.lineWidth = 1.4
        p.lineJoinStyle = .round
        return p
    }

    /// The same outline, open at the crown, its ends round.
    private static var edge: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(16.8, 11.75))
        p.curve(to: pt(18.9, 7.1), controlPoint1: pt(18.1, 10.6), controlPoint2: pt(18.9, 9.1))
        p.curve(to: pt(10, 0.7), controlPoint1: pt(18.9, 2.9), controlPoint2: pt(15.2, 0.7))
        p.curve(to: pt(1.1, 7.1), controlPoint1: pt(4.8, 0.7), controlPoint2: pt(1.1, 2.9))
        p.curve(to: pt(3.2, 11.75), controlPoint1: pt(1.1, 9.1), controlPoint2: pt(1.9, 10.6))
        p.lineWidth = 1.4
        p.lineCapStyle = .round
        return p
    }

    /// Flat narrow sepals high on the crown, their tips softened.
    private static var calyx: NSBezierPath {
        let p = NSBezierPath()
        let root = pt(10, 14.6)
        p.move(to: root)
        for (tip, over, under) in [
            (pt(4.8, 13.3), pt(7.2, 16), pt(7.6, 14)),
            (pt(7.3, 11.8), pt(7.4, 13.6), pt(9, 13.2)),
            (pt(12.7, 11.8), pt(11, 13.2), pt(12.6, 13.6)),
            (pt(15.2, 13.3), pt(12.4, 14), pt(12.8, 16)),
        ] {
            p.curve(to: tip, controlPoint1: over, controlPoint2: over)
            p.curve(to: root, controlPoint1: under, controlPoint2: under)
        }
        p.close()
        p.lineWidth = 0.8
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    private static var stalk: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(10, 14.6))
        p.curve(to: pt(11, 16.7), controlPoint1: pt(10, 15.6), controlPoint2: pt(10.4, 16.2))
        p.lineWidth = 2.4
        p.lineCapStyle = .round
        return p
    }

    /// The part of the clock face from `from` to `to`, both as turns from twelve.
    private static func sector(_ from: Double, _ to: Double) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: centre)
        p.appendArc(
            withCenter: centre, radius: 14, startAngle: 90 - 360 * from, endAngle: 90 - 360 * to, clockwise: true
        )
        p.close()
        return p
    }

    private static func draw(done: Double?, paused: CGFloat) {
        guard let context = NSGraphicsContext.current else { return }
        NSColor.black.set()
        if let done, done > 0 {
            context.saveGraphicsState()
            // One layer, so that fill and stroke do not double when faded.
            context.cgContext.setAlpha(1 - 0.65 * min(max(paused, 0), 1))
            context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            if done < 1 { sector(0, done).addClip() }
            solid.fill()
            solid.stroke()
            context.cgContext.endTransparencyLayer()
            context.restoreGraphicsState()
        }
        edge.stroke()
        // The leaves and stalk are the same in every state.
        let calyx = self.calyx
        let stalk = self.stalk
        context.saveGraphicsState()
        context.compositingOperation = .destinationOut
        for path in [calyx, stalk] {
            let rim = path.copy() as! NSBezierPath
            rim.lineWidth = path.lineWidth + 1.3
            rim.stroke()
        }
        context.restoreGraphicsState()
        NSColor.black.set()
        calyx.fill()
        calyx.stroke()
        stalk.stroke()
    }

    /// The tomato as an alarm clock, just standing there.
    private static func drawAlarm() {
        NSColor.black.set()
        func line(_ points: [NSPoint], _ width: CGFloat) {
            let p = NSBezierPath()
            p.move(to: points[0])
            points.dropFirst().forEach { p.line(to: $0) }
            p.lineWidth = width
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.stroke()
        }
        // The body, a little higher to leave room for the feet.
        let body = solid
        var lift = AffineTransform(translationByX: 10, byY: 1.6)
        lift.scale(x: 0.93, y: 0.93)
        lift.translate(x: -10, y: -0.7)
        body.transform(using: lift)
        // Feet first; the inside of the body then wipes what runs into it.
        line([pt(5.4, 2.8), pt(4.2, 0.95)], 1.8)
        line([pt(14.6, 2.8), pt(15.8, 0.95)], 1.8)
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        body.fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        body.stroke()
        line([pt(10, 10.4), pt(10, 7.4), pt(12.4, 6.2)], 1.5)
        // Two soft bells on the shoulders and the striker between, where
        // the stalk was.
        for side: CGFloat in [-1, 1] {
            let bell = NSBezierPath()
            bell.move(to: pt(10 + side * 8.9, 13.2))
            bell.curve(
                to: pt(10 + side * 4.3, 16.6),
                controlPoint1: pt(10 + side * 9.5, 16.6), controlPoint2: pt(10 + side * 7, 18.4)
            )
            bell.close()
            bell.lineWidth = 1
            bell.lineJoinStyle = .round
            bell.fill()
            bell.stroke()
        }
        line([pt(10, 14), pt(10, 16.4)], 2.2)
    }
}

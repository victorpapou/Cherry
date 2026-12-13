import AppKit

/// The menu bar's tomato, one colour (a template image, owner 2026-12-14):
/// an outline at rest, a pie of what is left while the pomodoro goes, and on
/// a pause cut open — the seeds show on the cut.
// CUSTOM-VIEW: AppKit has no control for a progress disc inside an
// NSStatusItem — the tomato is drawn into an NSImage.
enum TomatoIcon {
    /// `fill` is what is left of the phase, `nil` at rest; `open` 0…1 grows
    /// the seeds of a paused tomato.
    static func image(fill: Double?, open: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            draw(fill: fill, open: CGFloat(min(max(open, 0), 1.2)))
            return true
        }
        image.isTemplate = true
        return image
    }

    private static let centre = NSPoint(x: 10, y: 7.7)

    /// Wider than tall, with two shoulders and a dip for the stalk.
    private static var body: NSBezierPath {
        let p = NSBezierPath()
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
        p.move(to: pt(10, 13.2))
        p.curve(to: pt(18.3, 8), controlPoint1: pt(14.2, 15.6), controlPoint2: pt(18.3, 12.8))
        p.curve(to: pt(10, 0.7), controlPoint1: pt(18.3, 3.6), controlPoint2: pt(14.8, 0.7))
        p.curve(to: pt(1.7, 8), controlPoint1: pt(5.2, 0.7), controlPoint2: pt(1.7, 3.6))
        p.curve(to: pt(10, 13.2), controlPoint1: pt(1.7, 12.8), controlPoint2: pt(5.8, 15.6))
        p.close()
        return p
    }

    /// The star of leaves lying over the shoulders, and the bent stalk.
    private static var calyx: NSBezierPath {
        let p = NSBezierPath()
        let points: [(CGFloat, CGFloat)] = [
            (9.2, 14.2), (4.6, 14.6), (7.8, 12.6), (6.6, 9.8), (10, 11.6),
            (13.4, 9.8), (12.2, 12.6), (15.4, 14.6), (11, 14.2),
            (11.6, 16.6), (13.2, 17.3), (11.4, 17.9), (9.6, 16.8),
        ]
        p.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for point in points.dropFirst() { p.line(to: NSPoint(x: point.0, y: point.1)) }
        p.close()
        p.lineJoinStyle = .round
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

    /// Six seeds round the core, each pointing at it.
    private static func seeds(_ scale: CGFloat) -> NSBezierPath {
        let all = NSBezierPath()
        for index in 0..<6 {
            let angle = CGFloat(index) * .pi / 3
            let seed = NSBezierPath(ovalIn: NSRect(
                x: -1.25 * scale, y: -0.85 * scale, width: 2.5 * scale, height: 1.7 * scale
            ))
            var turn = AffineTransform(
                translationByX: centre.x + 4.6 * cos(angle), byY: centre.y - 2 + 3.1 * sin(angle)
            )
            turn.rotate(byRadians: angle)
            seed.transform(using: turn)
            all.append(seed)
        }
        return all
    }

    private static func draw(fill: Double?, open: CGFloat) {
        guard let context = NSGraphicsContext.current else { return }
        NSColor.black.set()
        let body = self.body
        if let fill {
            NSColor.black.withAlphaComponent(0.3).setFill()
            body.fill()
            if fill > 0 {
                context.saveGraphicsState()
                body.addClip()
                NSColor.black.setFill()
                if fill >= 1 { body.fill() } else { sector(0, fill).fill() }
                context.restoreGraphicsState()
            }
            if open > 0.01 {
                // Holes in what is left, pips on what has been cut away.
                if fill < 1 {
                    context.saveGraphicsState()
                    sector(fill, 1).addClip()
                    NSColor.black.setFill()
                    seeds(open).fill()
                    context.restoreGraphicsState()
                }
                if fill > 0 {
                    context.saveGraphicsState()
                    if fill < 1 { sector(0, fill).addClip() }
                    context.compositingOperation = .destinationOut
                    NSColor.black.setFill()
                    seeds(open).fill()
                    context.restoreGraphicsState()
                }
            }
        } else {
            NSColor.black.setStroke()
            body.lineWidth = 1.4
            body.stroke()
        }
        // A clear rim keeps the leaves apart from a full body.
        let calyx = self.calyx
        context.saveGraphicsState()
        context.compositingOperation = .destinationOut
        calyx.lineWidth = 1.8
        calyx.stroke()
        context.restoreGraphicsState()
        NSColor.black.setFill()
        calyx.fill()
    }
}

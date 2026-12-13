import AppKit

/// The menu bar's tomato, one colour (a template image, owner 2026-12-14):
/// an outline at rest, a pie of what is left while the pomodoro goes, and on
/// a pause a whole slice with its seeds.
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

    private static let centre = NSPoint(x: 10, y: 7.2)

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

    /// Much wider than tall and round underneath: a strawberry is neither.
    private static var body: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(10, 13))
        p.curve(to: pt(18.9, 7.4), controlPoint1: pt(15, 14.8), controlPoint2: pt(18.9, 12))
        p.curve(to: pt(10, 0.6), controlPoint1: pt(18.9, 3), controlPoint2: pt(15.2, 0.6))
        p.curve(to: pt(1.1, 7.4), controlPoint1: pt(4.8, 0.6), controlPoint2: pt(1.1, 3))
        p.curve(to: pt(10, 13), controlPoint1: pt(1.1, 12), controlPoint2: pt(5, 14.8))
        p.close()
        return p
    }

    /// Narrow pointed sepals round the foot of the stalk, their tips softened.
    private static var calyx: NSBezierPath {
        let p = NSBezierPath()
        let root = pt(10, 13.6)
        p.move(to: root)
        for (tip, over, under) in [
            (pt(4.4, 12.6), pt(7, 15.2), pt(7.6, 13)),
            (pt(7.4, 10.2), pt(7.2, 12.6), pt(9, 12)),
            (pt(12.6, 10.2), pt(11, 12), pt(12.8, 12.6)),
            (pt(15.6, 12.6), pt(12.4, 13), pt(13, 15.2)),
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

    /// Short, thick and round at the end.
    private static var stalk: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: pt(10, 13.4))
        p.curve(to: pt(11, 16.4), controlPoint1: pt(10, 14.8), controlPoint2: pt(10.3, 15.7))
        p.lineWidth = 2.6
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

    /// A tomato slice: a thick wall, four wide chambers of jelly with walls
    /// meeting at the core, two seeds in each (even-odd, so they stay solid).
    private static func chambers(_ scale: CGFloat) -> NSBezierPath {
        let all = NSBezierPath()
        all.windingRule = .evenOdd
        let core = pt(10, 6.7)
        for middle: CGFloat in [45, 135, 225, 315] {
            // `reach` 1 is the inner side of the wall.
            func at(_ degrees: CGFloat, _ reach: CGFloat) -> NSPoint {
                let angle = (middle + degrees) * .pi / 180
                return pt(core.x + 6.9 * reach * scale * cos(angle), core.y + 4.7 * reach * scale * sin(angle))
            }
            all.move(to: at(0, 0.2))
            all.curve(to: at(-36, 0.8), controlPoint1: at(-30, 0.3), controlPoint2: at(-42, 0.56))
            all.curve(to: at(0, 1), controlPoint1: at(-27, 1.02), controlPoint2: at(-14, 1))
            all.curve(to: at(36, 0.8), controlPoint1: at(14, 1), controlPoint2: at(27, 1.02))
            all.curve(to: at(0, 0.2), controlPoint1: at(42, 0.56), controlPoint2: at(30, 0.3))
            all.close()
            for side: CGFloat in [-1, 1] {
                let seed = at(side * 15, 0.62)
                let size = 1.25 * scale
                all.appendOval(in: NSRect(x: seed.x - size / 2, y: seed.y - size / 2, width: size, height: size))
            }
        }
        return all
    }

    private static func draw(fill: Double?, open: CGFloat) {
        guard let context = NSGraphicsContext.current else { return }
        NSColor.black.set()
        let body = self.body
        if let fill {
            // A pause makes the tomato whole and cuts it open: the pie's edge
            // would run through the seeds (owner 2026-12-14).
            let left = fill + (1 - fill) * Double(min(open, 1))
            NSColor.black.withAlphaComponent(0.3).setFill()
            body.fill()
            if left > 0 {
                context.saveGraphicsState()
                body.addClip()
                NSColor.black.setFill()
                if left >= 1 { body.fill() } else { sector(0, left).fill() }
                context.restoreGraphicsState()
            }
            if open > 0.01 {
                context.saveGraphicsState()
                context.compositingOperation = .destinationOut
                NSColor.black.setFill()
                chambers(open).fill()
                context.restoreGraphicsState()
            }
        } else {
            NSColor.black.setStroke()
            body.lineWidth = 1.4
            body.stroke()
        }
        // A clear rim keeps the leaves apart from a full body. A slice has
        // next to none: they draw back as it opens.
        let calyx = self.calyx
        let stalk = self.stalk
        var tuck = AffineTransform(translationByX: 10, byY: 14)
        tuck.scale(1 - 0.45 * min(open, 1))
        tuck.translate(x: -10, y: -14)
        calyx.transform(using: tuck)
        stalk.transform(using: tuck)
        context.saveGraphicsState()
        context.compositingOperation = .destinationOut
        for path in [calyx, stalk] {
            let rim = path.copy() as! NSBezierPath
            rim.lineWidth = path.lineWidth + 1.6
            rim.stroke()
        }
        context.restoreGraphicsState()
        NSColor.black.set()
        calyx.fill()
        calyx.stroke()
        stalk.stroke()
    }
}

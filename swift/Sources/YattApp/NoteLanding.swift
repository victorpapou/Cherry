import AppKit
import QuartzCore

/// A new note's plate arrives as a sheet of paper on the wind (owner
/// 2026-12-14): it sails in from above, swinging from side to side like a
/// falling leaf, bending as it goes, and lies down flat. The sheet is cut into
/// strips so it can bend; each frame is laid out ahead.
final class NoteLanding: NSView {
    static let strips = 7
    static let duration: CFTimeInterval = 1.1
    private static let reach: CGFloat = 90

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where strip `index` of a sheet `size` big is at `t` of the flight
    /// (y up, about the spot it lands on).
    static func pose(_ index: Int, t: CGFloat, size: CGSize) -> CATransform3D {
        // Fast at first, braking hard: the air holds the sheet before it lies.
        let away = pow(1 - t, 2.2)
        let swing = sin(t * .pi * 3.2)
        let glide = cos(t * .pi * 3.2)
        // A wave running along the sheet, dying out as it settles.
        func bend(_ i: Int) -> CGFloat {
            let s = (CGFloat(i) + 0.5) / CGFloat(strips)
            return 1.3 * pow(1 - t, 1.4) * sin(s * .pi * 1.6 - t * .pi * 5)
        }
        let width = size.width / CGFloat(strips)
        var x: CGFloat = 0, z: CGFloat = 0, mine = (x: CGFloat(0), z: CGFloat(0))
        for i in 0..<strips {
            let dx = width * cos(bend(i)), dz = width * sin(bend(i))
            if i == index { mine = (x + dx / 2, z + dz / 2) }
            x += dx
            z += dz
        }
        var m = CATransform3DMakeRotation(-bend(index), 0, 1, 0)
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(mine.x - x / 2, 0, mine.z - z / 2))
        let grow = 1 + 0.45 * away
        m = CATransform3DConcat(m, CATransform3DMakeScale(grow, grow, grow))
        // It lies over on its side of the swing, nose down, and turns.
        m = CATransform3DConcat(m, CATransform3DMakeRotation(1.15 * away * abs(glide) + 0.5 * away, 1, 0, 0))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(-0.75 * glide * pow(1 - t, 1.3), 0, 0, 1))
        var lens = CATransform3DIdentity
        lens.m34 = -1 / 180
        m = CATransform3DConcat(m, lens)
        // Each swing lifts it a little at its far end.
        let lift = 9 * abs(swing) * (1 - t) * (1 - t)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(
            54 * away + 24 * swing * (1 - t) * (1 - t), 46 * away + lift, 0
        ))
    }

    /// Flies `sheet` onto `target` (in `host`'s coordinates).
    static func fly(_ sheet: CGImage, to target: NSRect, in host: NSView, done: @escaping @MainActor () -> Void) {
        let view = NoteLanding(frame: target.insetBy(dx: -reach, dy: -reach))
        view.wantsLayer = true
        host.addSubview(view)
        guard let ground = view.layer else { return done() }
        let size = target.size
        let centre = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let frames = 66
        let times = (0...frames).map { CGFloat($0) / CGFloat(frames) }
        func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = duration
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: key)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                done()
                view.removeFromSuperview()
            }
        }
        // The shadow closes in under the sheet as it comes down.
        let shadow = CALayer()
        shadow.bounds = CGRect(origin: .zero, size: size)
        shadow.position = centre
        shadow.shadowPath = CGPath(roundedRect: shadow.bounds, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
        shadow.shadowOpacity = 1
        shadow.shadowOffset = .zero
        ground.addSublayer(shadow)
        animate(shadow, "shadowOpacity", times.map { Float(0.28 * min(1, (1 - $0) * 2.5) * min(1, $0 * 4)) })
        animate(shadow, "shadowRadius", times.map { 1 + 9 * pow(1 - $0, 2) })
        animate(shadow, "position", times.map {
            let away = pow(1 - $0, 2.2)
            return NSValue(point: NSPoint(x: centre.x + 40 * away, y: centre.y + 14 * away - 2 * (1 - $0)))
        })
        for index in 0..<strips {
            let strip = CALayer()
            // A hair over one strip's width, so no seams show.
            strip.bounds = CGRect(x: 0, y: 0, width: size.width / CGFloat(strips) + 0.4, height: size.height)
            strip.position = centre
            strip.contents = sheet
            strip.contentsRect = CGRect(x: CGFloat(index) / CGFloat(strips), y: 0, width: 1 / CGFloat(strips), height: 1)
            ground.addSublayer(strip)
            animate(strip, "transform", times.map { NSValue(caTransform3D: pose(index, t: $0, size: size)) })
            animate(strip, "opacity", times.map { Float(min(1, $0 * 7)) })
        }
        CATransaction.commit()
    }
}

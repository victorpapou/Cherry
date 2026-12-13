import AppKit
import QuartzCore

/// A new note's plate arrives as a sheet of paper on the wind (owner
/// 2026-12-14): it flies in from the words' side, goes round a loop, bending as
/// it goes, and lies down flat. A note taken away is dropped. The sheet is cut
/// into strips so it can bend; each frame is laid out ahead.
final class NoteLanding: NSView {
    static let strips = 7
    static let duration: CFTimeInterval = 1.0
    private static let reach: CGFloat = 170

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where strip `index` of a sheet `size` big is at `t` of the flight
    /// (y up, about the spot it lands on).
    static func pose(_ index: Int, t: CGFloat, size: CGSize) -> CATransform3D {
        // Braking all the way: the air holds the sheet before it lies.
        let along = 1 - pow(1 - t, 2)
        let away = 1 - along
        // The loop, in the middle of the way.
        let turn = min(max((along - 0.2) / 0.65, 0), 1)
        let angle = 2 * .pi * turn * turn * (3 - 2 * turn)
        // A wave running along the sheet, dying out as it settles.
        func bend(_ i: Int) -> CGFloat {
            let s = (CGFloat(i) + 0.5) / CGFloat(strips)
            return 1.1 * pow(1 - t, 1.3) * sin(s * .pi * 1.6 - t * .pi * 5)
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
        let grow = 1 + 0.3 * away
        m = CATransform3DConcat(m, CATransform3DMakeScale(grow, grow, grow))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(0.9 * away, 1, 0, 0))
        // Its nose follows the loop: one whole turn over.
        m = CATransform3DConcat(m, CATransform3DMakeRotation(angle, 0, 0, 1))
        var lens = CATransform3DIdentity
        lens.m34 = -1 / 180
        m = CATransform3DConcat(m, lens)
        let radius: CGFloat = 24
        return CATransform3DConcat(m, CATransform3DMakeTranslation(
            -130 * away + radius * sin(angle), radius * (1 - cos(angle)) - 8 * sin(.pi * along), 0
        ))
    }

    /// Lets `sheet` go from `target`: it tumbles down and fades.
    static func drop(_ sheet: CGImage, from target: NSRect, in host: NSView) {
        let view = NoteLanding(frame: target.insetBy(dx: -reach, dy: -reach))
        view.wantsLayer = true
        host.addSubview(view)
        let paper = CALayer()
        paper.bounds = CGRect(origin: .zero, size: target.size)
        paper.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        paper.contents = sheet
        paper.opacity = 0
        view.layer?.addSublayer(paper)
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { view.removeFromSuperview() } }
        let times = (0...30).map { CGFloat($0) / 30 }
        let fall = CAKeyframeAnimation(keyPath: "transform")
        // A little toss up, then down, tipping over.
        fall.values = times.map { t in
            var m = CATransform3DMakeRotation(-2.2 * t, 0, 0, 1)
            m = CATransform3DConcat(m, CATransform3DMakeRotation(1.6 * t, 1, 0, 0))
            return NSValue(caTransform3D: CATransform3DConcat(
                m, CATransform3DMakeTranslation(22 * t, 36 * t - 130 * t * t, 0)
            ))
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = times.map { Float(1 - pow($0, 3)) }
        let both = CAAnimationGroup()
        both.animations = [fall, fade]
        both.duration = 0.6
        paper.add(both, forKey: "drop")
        CATransaction.commit()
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

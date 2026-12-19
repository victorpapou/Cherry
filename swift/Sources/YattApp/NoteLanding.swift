import AppKit
import QuartzCore

/// A new note's plate flies in as a sheet of paper and a note taken away
/// twists off (owner 2026-12-14, tuned frame by frame on video). The sheet is
/// drawn as vector outlines laid out ahead for every frame.
final class NoteLanding: NSView {
    enum Way { case landing, falling }

    static let landing = Motion.Time.noteLand
    static let falling = Motion.Time.noteFall
    /// The length the flight's shape was tuned at: playing it faster keeps it.
    private static let tuned: CGFloat = 1.9
    private static let reach: CGFloat = 70
    private static let size = CGSize(width: 18, height: 14)
    private static let radius: CGFloat = 4.5

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - Where the sheet is at a moment

    struct Pose {
        var at = CGPoint.zero
        var roll: CGFloat = 0, bow: CGFloat = 0, axis: CGFloat = 0
        var flip: CGFloat = 0, scale: CGFloat = 1, alpha: CGFloat = 1

        /// A point of the flat sheet (about its middle, y up): bowed without
        /// stretching, turned over, seen with perspective.
        func place(_ p: CGPoint) -> CGPoint {
            let c = cos(axis), s = sin(axis)
            let d = p.x * c + p.y * s, e = -p.x * s + p.y * c
            let bent = abs(bow) > 1e-4
            let d2 = bent ? sin(bow * d) / bow : d, z = bent ? (1 - cos(bow * d)) / bow : 0
            let x = d2 * c - e * s, y = d2 * s + e * c
            let near = scale / (1 - (-x * sin(flip) + z * cos(flip)) / 40)
            let x2 = (x * cos(flip) + z * sin(flip)) * near, y2 = y * near
            return CGPoint(
                x: at.x + x2 * cos(roll) - y2 * sin(roll), y: at.y + x2 * sin(roll) + y2 * cos(roll)
            )
        }
    }

    private static func ease(_ a: CGFloat) -> CGFloat {
        let a = min(max(a, 0), 1)
        return a * a * (3 - 2 * a)
    }

    /// A cubic-bezier timing, as in CSS.
    private static func timing(_ t: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGFloat {
        func at(_ m: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            3 * (1 - m) * (1 - m) * m * a + 3 * (1 - m) * m * m * b + m * m * m
        }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<30 {
            let middle = (low + high) / 2
            if at(middle, x1, x2) < t { low = middle } else { high = middle }
        }
        return at(low, y1, y2)
    }

    /// A monotone curve through many points that ends dead still.
    private static func smooth(_ points: [(CGFloat, CGFloat)], _ x: CGFloat) -> CGFloat {
        let n = points.count
        let h = (0..<n - 1).map { points[$0 + 1].0 - points[$0].0 }
        let d = (0..<n - 1).map { (points[$0 + 1].1 - points[$0].1) / h[$0] }
        var m = [d[0]]
        for i in 1..<n - 1 { m.append(d[i - 1] * d[i] <= 0 ? 0 : 2 / (1 / d[i - 1] + 1 / d[i])) }
        m.append(0)
        let i = (0..<n - 1).first { x <= points[$0 + 1].0 } ?? n - 2
        let s = (x - points[i].0) / h[i], s2 = s * s, s3 = s2 * s
        return (2 * s3 - 3 * s2 + 1) * points[i].1 + (s3 - 2 * s2 + s) * h[i] * m[i]
            + (-2 * s3 + 3 * s2) * points[i + 1].1 + (s3 - s2) * h[i] * m[i + 1]
    }

    private typealias Curve = (CGPoint, CGPoint, CGPoint, CGPoint)

    private static func walk(_ curves: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)])
        -> [CGPoint] {
        curves.flatMap { c in
            (0...200).map { step -> CGPoint in
                let t = CGFloat(step) / 200, m = 1 - t
                let a = m * m * m, b = 3 * m * m * t, d = 3 * m * t * t, e = t * t * t
                return CGPoint(x: a * c.0 + b * c.2 + d * c.4 + e * c.6, y: a * c.1 + b * c.3 + d * c.5 + e * c.7)
            }
        }
    }

    /// The point `share` of the way along a polyline, by length.
    private static func along(_ points: [CGPoint], _ share: CGFloat) -> CGPoint {
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) {
            lengths.append(lengths[lengths.count - 1] + hypot(b.x - a.x, b.y - a.y))
        }
        let want = share * lengths[lengths.count - 1]
        return points[lengths.firstIndex { $0 >= want } ?? points.count - 1]
    }

    /// Offsets from the landing spot: in from the words' side, off downwards.
    private static let wayIn = walk([(-34, 3, -26, -3, -20, 9, -13, 9), (-13, 9, -7, 9, -6, 0, 0, 0)])
    private static let wayOff = walk([(0, 0, 3, 2, 5, -4, 6, -12)])
    private static let place: [(CGFloat, CGFloat)] = [
        (0.1, 0.48), (0.2, 0.60), (0.3, 0.70), (0.4, 0.78), (0.5, 0.845), (0.6, 0.898), (0.7, 0.938),
        (0.8, 0.968), (0.88, 0.985), (0.95, 0.996), (1, 1),
    ]
    private static let turn: [(CGFloat, CGFloat)] = [
        (0, 0), (0.12, 0.17), (0.25, 0.35), (0.38, 0.51), (0.5, 0.65), (0.62, 0.77), (0.74, 0.87),
        (0.85, 0.94), (0.93, 0.98), (1, 1),
    ]

    static func pose(_ t: CGFloat, _ way: Way) -> Pose {
        var pose = Pose()
        switch way {
        case .landing:
            // Where it is and how far it has turned are timed apart, so the
            // turn is still finishing while the sheet settles; the last seven
            // frames are of a flat sheet.
            let start = timing(0.235, 0.34, 0.22, 0.22, 1)
            let flat = 1 - 7 / 60 / tuned
            let first = start / 0.85
            let q = first + (1 - first) * smooth(turn, min(1, t / flat))
            let v = 0.85 * q
            pose.at = along(wayIn, smooth([(0, start)] + place, t))
            pose.flip = 2 * .pi * ease(q)
            let depth = pow(sin(.pi * ease(q)), 2)
            pose.roll = 48 * .pi / 180 * sin(v * .pi * 2) * pow(max(1 - v, 0), 0.8) * (1 - pow(q, 6))
            pose.bow = 0.15 * sin(v * .pi * 2.3 + 0.5) * pow(max(1 - q, 0), 0.96)
            pose.axis = (28 + 25 * v) * .pi / 180
            pose.scale = 1 + 0.3 * depth
            pose.alpha = min(1, 0.3 + 0.7 * t * tuned / 0.18)
        case .falling:
            let u = timing(t, 0.65, 0, 0.35, 1)
            pose.at = along(wayOff, u)
            pose.flip = u * .pi * 0.4
            pose.roll = -62 * .pi / 180 * u
            pose.bow = 0.11 * ease(u * 1.6)
            pose.axis = 35 * .pi / 180
            pose.scale = 1 - 0.14 * u
            pose.alpha = 1 - u * u * u
        }
        // Seen near edge on, a bowed sheet's outline crossed itself into knots
        // and tails: it flattens as it turns edge on.
        pose.bow *= pow(cos(pose.flip), 2)
        return pose
    }

    // MARK: - The sheet's outlines

    /// A rectangle with continuous corners about its middle, as points.
    private static let rim: [CGPoint] = {
        let (a, b, c, d, e, f, g): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) =
            (1.52866, 1.08849, 0.86841, 0.63149, 0.07491, 0.37282, 0.16906)
        let corner = walk([(a, 0, b, 0, c, 0, d, e), (d, e, f, g, g, f, e, d), (e, d, 0, c, 0, b, 0, a)])
            .enumerated().filter { $0.offset % 8 == 0 }.map(\.element)
        var out: [CGPoint] = []
        for (sx, sy, back) in [(1, 1, true), (-1, 1, false), (-1, -1, true), (1, -1, false)] as [(CGFloat, CGFloat, Bool)] {
            let points = corner.map {
                CGPoint(x: sx * (size.width / 2 - $0.x * radius), y: sy * (size.height / 2 - $0.y * radius))
            }
            out += back ? points.reversed() : points
        }
        // Straight sides too are cut fine, so they can bow.
        return zip(out, out.dropFirst() + out.prefix(1)).flatMap { p, q in
            let parts = max(1, Int(hypot(q.x - p.x, q.y - p.y) / 0.4))
            return (0..<parts).map {
                let t = CGFloat($0) / CGFloat(parts)
                return CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
            }
        }
    }()

    static let lines: [[CGPoint]] = [(3, 9), (0, 9), (-3, 5.5)].map { (y: CGFloat, width: CGFloat) in
        (0...24).map { CGPoint(x: -4.5 + width * CGFloat($0) / 24, y: y) }
    }

    /// The sheet's edge in a pose, about its middle, y up.
    static func points(_ pose: Pose) -> [CGPoint] { rim.map { pose.place($0) } }

    static func outline(_ pose: Pose, about centre: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points(pose).map { CGPoint(x: $0.x + centre.x, y: $0.y + centre.y) })
        path.closeSubpath()
        return path
    }

    static func writing(_ pose: Pose, about centre: CGPoint) -> CGPath {
        let path = CGMutablePath()
        for line in lines {
            path.addLines(between: line.map { pose.place($0) }.map { CGPoint(x: $0.x + centre.x, y: $0.y + centre.y) })
        }
        return path
    }

    // MARK: - Playing

    /// Flies the plate onto `target` (in `host`'s coordinates).
    static func fly(to target: NSRect, in host: NSView, done: @escaping @MainActor () -> Void) {
        play(.landing, target, host, done: done)
    }

    /// Lets the plate at `target` go.
    static func drop(from target: NSRect, in host: NSView, done: @escaping @MainActor () -> Void) {
        play(.falling, target, host, done: done)
    }

    private static func play(_ way: Way, _ target: NSRect, _ host: NSView, done: @escaping @MainActor () -> Void) {
        let view = NoteLanding(frame: target.insetBy(dx: -reach, dy: -reach))
        view.wantsLayer = true
        host.addSubview(view)
        guard let ground = view.layer else { return done() }
        var ink = CGColor(gray: 0.7, alpha: 1), paper = CGColor(gray: 1, alpha: 1)
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            ink = NSColor.tertiaryLabelColor.cgColor
            paper = NSColor.textBackgroundColor.cgColor
        }
        let length = way == .landing ? landing : falling
        let frames = Int(length * 120)
        let poses = (0...frames).map { pose(CGFloat($0) / CGFloat(frames), way) }
        let centre = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let outlines = poses.map { outline($0, about: centre) }
        func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = length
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
        let sheet = CALayer()
        sheet.frame = view.bounds
        ground.addSublayer(sheet)
        func shape(_ width: CGFloat, fill: CGColor?) -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.frame = view.bounds
            shape.fillColor = fill
            shape.strokeColor = ink
            shape.lineWidth = width
            shape.lineJoin = .round
            shape.lineCap = .round
            shape.contentsScale = host.window?.backingScaleFactor ?? 2
            return shape
        }
        let face = shape(1, fill: paper)
        sheet.addSublayer(face)
        animate(face, "path", outlines)
        let text = shape(1.1, fill: nil)
        sheet.addSublayer(text)
        animate(text, "path", poses.map { writing($0, about: centre) })
        // The writing never pokes past the edge, and is gone on the back and
        // edge on.
        let mask = CAShapeLayer()
        mask.frame = view.bounds
        mask.fillColor = .black
        text.mask = mask
        animate(mask, "path", outlines)
        animate(text, "opacity", poses.map { Float(ease((cos($0.flip) - 0.15) / 0.35)) })
        animate(sheet, "opacity", poses.map { Float($0.alpha) })
        CATransaction.commit()
    }
}

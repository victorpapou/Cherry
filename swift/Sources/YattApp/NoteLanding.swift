import AppKit
import QuartzCore

/// A new note's plate arrives as a leaf of paper on the wind (owner
/// 2026-12-14): it flies in from the words' side, goes round a loop, its
/// surface waving, twisting and curling, and lies down flat. A note taken away
/// is let go: it crumples a little and flutters down. The sheet is a mesh of
/// tiles, each warped to its four corners; every frame is laid out ahead.
final class NoteLanding: NSView {
    static let columns = 11
    static let rows = 8
    static let flight: CFTimeInterval = 1.1
    static let fall: CFTimeInterval = 0.8
    private static let reach: CGFloat = 170

    enum Way { case landing, falling }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A point of the sheet (`u`, `v` from 0 to 1, y up) at `t`: where it is
    /// seen, about the landing spot, and how far it is turned from the light.
    static func vertex(_ u: CGFloat, _ v: CGFloat, t: CGFloat, size: CGSize, way: Way) -> CGPoint3 {
        let along = way == .landing ? 1 - pow(1 - t, 2) : t
        // How far from flat: flying in it dies out, falling off it grows.
        let loose = way == .landing ? pow(1 - t, 1.2) : min(1, t * 3)
        var x = (u - 0.5) * size.width, y = (v - 0.5) * size.height
        let wave = t * .pi * (way == .landing ? 6 : 5)
        // A wave along the leaf, a lesser one across, and two corners curling.
        var z = size.width * loose * (
            0.24 * sin(u * .pi * 1.7 - wave)
                + 0.1 * sin(v * .pi * 1.4 - wave * 1.3 + u * 2)
                + 0.42 * pow(u * v, 2) + 0.3 * pow((1 - u) * (1 - v), 2) * sin(wave * 0.7)
        )
        // The wind wrings it along its length.
        let twist = (u - 0.5) * 1.5 * loose * sin(wave * 0.6 + 1)
        (y, z) = (y * cos(twist) - z * sin(twist), y * sin(twist) + z * cos(twist))
        func roll(_ a: CGFloat) { (x, y) = (x * cos(a) - y * sin(a), x * sin(a) + y * cos(a)) }
        func pitch(_ a: CGFloat) { (y, z) = (y * cos(a) - z * sin(a), y * sin(a) + z * cos(a)) }
        func yaw(_ a: CGFloat) { (x, z) = (x * cos(a) + z * sin(a), -x * sin(a) + z * cos(a)) }
        let move: CGPoint
        switch way {
        case .landing:
            let away = 1 - along
            let turn = min(max((along - 0.2) / 0.65, 0), 1)
            let angle = 2 * .pi * turn * turn * (3 - 2 * turn)
            let grow = 1 + 0.3 * away
            (x, y, z) = (x * grow, y * grow, z * grow)
            pitch(0.9 * away)
            yaw(0.5 * away * sin(wave * 0.5))
            roll(angle)
            move = CGPoint(x: -130 * away + 24 * sin(angle), y: 24 * (1 - cos(angle)) - 8 * sin(.pi * along))
        case .falling:
            pitch(1.3 * t * sin(t * .pi * 2.5))
            yaw(1.1 * t * sin(t * .pi * 2))
            roll(-0.9 * t + 0.6 * sin(t * .pi * 3) * t)
            // Side to side as a leaf drops, lifting at the end of each swing.
            move = CGPoint(x: 18 * sin(t * .pi * 3) + 14 * t, y: 24 * t - 96 * t * t + 7 * abs(sin(t * .pi * 3)) * t)
        }
        let near = 1 / (1 - z / 180)
        // The slope along the wave shades it.
        return CGPoint3(x: x * near + move.x, y: y * near + move.y,
                        shade: min(0.22, loose * abs(cos(u * .pi * 1.7 - wave)) * 0.2))
    }

    struct CGPoint3 { var x, y, shade: CGFloat }

    /// The transform that lays a `size` tile, centred on its own position,
    /// onto the corners `q` (from bottom left, anticlockwise): the nearest
    /// parallelogram. A true perspective fit blows up on a tile seen edge on.
    static func warp(_ size: CGSize, onto q: [CGPoint3]) -> CATransform3D {
        var m = CATransform3DIdentity
        m.m11 = (q[1].x - q[0].x + q[2].x - q[3].x) / 2 / size.width
        m.m12 = (q[1].y - q[0].y + q[2].y - q[3].y) / 2 / size.width
        m.m21 = (q[3].x - q[0].x + q[2].x - q[1].x) / 2 / size.height
        m.m22 = (q[3].y - q[0].y + q[2].y - q[1].y) / 2 / size.height
        m.m41 = q.reduce(0) { $0 + $1.x } / 4
        m.m42 = q.reduce(0) { $0 + $1.y } / 4
        return m
    }

    /// The four corners of a tile at `t`, a hair apart so no seams show.
    static func corners(_ column: Int, _ row: Int, t: CGFloat, size: CGSize, way: Way) -> [CGPoint3] {
        let q = [(0, 0), (1, 0), (1, 1), (0, 1)].map {
            vertex(CGFloat(column + $0.0) / CGFloat(columns), CGFloat(row + $0.1) / CGFloat(rows),
                   t: t, size: size, way: way)
        }
        let cx = q.reduce(0) { $0 + $1.x } / 4, cy = q.reduce(0) { $0 + $1.y } / 4
        return q.map {
            let dx = $0.x - cx, dy = $0.y - cy, length = max(hypot(dx, dy), 0.01)
            return CGPoint3(x: $0.x + dx / length * 0.35, y: $0.y + dy / length * 0.35, shade: $0.shade)
        }
    }

    /// Flies `sheet` onto `target` (in `host`'s coordinates).
    static func fly(_ sheet: CGImage, to target: NSRect, in host: NSView, done: @escaping @MainActor () -> Void) {
        play(.landing, sheet, target, host, done: done)
    }

    /// Lets `sheet` go from `target`: it flutters down and fades.
    static func drop(_ sheet: CGImage, from target: NSRect, in host: NSView) {
        play(.falling, sheet, target, host, done: {})
    }

    private static func play(
        _ way: Way, _ sheet: CGImage, _ target: NSRect, _ host: NSView, done: @escaping @MainActor () -> Void
    ) {
        let view = NoteLanding(frame: target.insetBy(dx: -reach, dy: -reach))
        view.wantsLayer = true
        host.addSubview(view)
        guard let ground = view.layer else { return done() }
        let tile = CGSize(width: target.width / CGFloat(columns), height: target.height / CGFloat(rows))
        let frames = 60
        let times = (0...frames).map { CGFloat($0) / CGFloat(frames) }
        let length = way == .landing ? flight : fall
        func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = length
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: key)
        }
        let seen = times.map {
            Float(way == .landing ? min(1, $0 * 7) : 1 - pow($0, 3))
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                done()
                view.removeFromSuperview()
            }
        }
        let wide = CGFloat(sheet.width) / CGFloat(columns), high = CGFloat(sheet.height) / CGFloat(rows)
        for column in 0..<columns {
            for row in 0..<rows {
                let piece = CALayer()
                piece.bounds = CGRect(origin: .zero, size: tile)
                piece.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                // The picture's rows count from the top, the mesh's from the foot.
                piece.contents = sheet.cropping(to: CGRect(
                    x: CGFloat(column) * wide, y: CGFloat(rows - 1 - row) * high, width: wide, height: high
                ).integral)
                let shade = CALayer()
                shade.frame = piece.bounds
                shade.backgroundColor = NSColor.black.cgColor
                shade.opacity = 0
                piece.addSublayer(shade)
                ground.addSublayer(piece)
                let shapes = times.map { corners(column, row, t: $0, size: target.size, way: way) }
                animate(piece, "transform", shapes.map { NSValue(caTransform3D: warp(tile, onto: $0)) })
                animate(piece, "opacity", seen)
                animate(shade, "opacity", shapes.map { q in Float(q.reduce(0) { $0 + $1.shade } / 4) })
            }
        }
        CATransaction.commit()
    }
}

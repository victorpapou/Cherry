import Foundation

/// The motion of the menu bar's circle, worked out once (owner 2026-12-24,
/// tuned on a prototype): the logo's tail goes round it as a soft ball with a
/// stalk on it would turn, and a click makes it nod.
enum TomatoTurn {
    struct Moment {
        /// The tail's angle, degrees: 0 as on the logo, ±180 behind.
        var angle: CGFloat = 0
        /// How much longer the ball is along the orbit, and shorter across.
        var stretch: CGFloat = 0
        /// Where the stalk's weight draws it, pt.
        var shift = CGPoint.zero
        /// The face's own turn, radians, dying away.
        var spin: CGFloat = 0
    }

    /// Across the spin axis on the screen: where a turning ball widens.
    static let axis: CGFloat = {
        let a = atan2(pole.0, -pole.1) + .pi / 2
        return a - (a / .pi).rounded(.down) * .pi - .pi / 2
    }()

    /// From behind all the way round, and from the logo's place at launch.
    static let round = moments(from: -.pi)
    static let launch = moments(from: 0)
    /// The nod, 0…1 of its depth.
    static let nod = swing()
    /// Past this the new state opens; before it the circle is whole.
    static let opens: CGFloat = 106

    static func at(_ time: CGFloat, of moments: [Moment]) -> Moment {
        moments[min(max(Int(time * CGFloat(moments.count)), 0), moments.count - 1)]
    }

    /// When the tail is out of the way, 0…1.
    static func opening(of moments: [Moment]) -> CGFloat {
        CGFloat(moments.firstIndex { $0.angle > opens } ?? 0) / CGFloat(moments.count)
    }

    static func soft(_ v: CGFloat) -> CGFloat {
        let u = min(max(v, 0), 1)
        return u * u * (3 - 2 * u)
    }

    private static let steps = 1920
    private static let look: CGFloat = 17 * .pi / 180, lean: CGFloat = 30 * .pi / 180
    private static let pole = (-sin(lean) * cos(look), cos(lean) * cos(look), sin(look))
    /// Where the tail sits on the ball at 0°.
    private static let seat: (CGFloat, CGFloat, CGFloat) = {
        let l = (0.26 * 0.26 + 0.39 * 0.39 + 0.88 * 0.88 as CGFloat).squareRoot()
        return (0.26 / l, 0.39 / l, 0.88 / l)
    }()

    /// The seat on the screen, turned by `a` about the pole.
    private static func place(_ a: CGFloat) -> CGPoint {
        let (x, y, z) = seat, (i, j, k) = pole
        let along = (x * i + y * j + z * k) * (1 - cos(a))
        return CGPoint(
            x: x * cos(a) + (j * z - k * y) * sin(a) + i * along,
            y: y * cos(a) + (k * x - i * z) * sin(a) + j * along
        )
    }

    /// Only the speed of the turn is given: quickly up, then a long gentle
    /// stop. The speed makes the forces, the forces move the ball.
    private static func moments(from start: CGFloat) -> [Moment] {
        let bulge: CGFloat = 0.053, pull: CGFloat = 0.5, drag: CGFloat = 4.5, carry: CGFloat = 0.17
        let flesh = 2 * CGFloat.pi * 2.1, seat = 2 * CGFloat.pi * 3.2
        let dt = 1 / CGFloat(steps), far = .pi - start, top = far * 12 / 27 * 4
        var e: CGFloat = 0, ev: CGFloat = 0, p = CGPoint.zero, pv = CGPoint.zero, f: CGFloat = 0, fv: CGFloat = 0
        var out: [Moment] = []
        for i in 0..<steps {
            let u = CGFloat(i) * dt
            let angle = start + far * (6 * u * u - 8 * u * u * u + 3 * u * u * u * u)
            let speed = far * 12 * u * (1 - u) * (1 - u)
            let force = (speed / top) * (speed / top), to = place(angle)
            ev += dt * (flesh * flesh * (bulge * force - e) - 0.6 * flesh * ev)
            e += dt * ev
            pv.x += dt * (seat * seat * (pull * force * to.x - p.x) - 1.6 * seat * pv.x)
            pv.y += dt * (seat * seat * (pull * force * to.y - p.y) - 1.6 * seat * pv.y)
            p.x += dt * pv.x
            p.y += dt * pv.y
            fv += dt * drag * 2 * (carry * speed - fv)
            f += dt * fv
            out.append(Moment(angle: angle * 180 / .pi, stretch: e, shift: p, spin: f))
        }
        // Everything comes to rest with the turn.
        let rest = f
        for i in out.indices {
            let left = 1 - soft((CGFloat(i) * dt - 0.7) / 0.3)
            out[i].stretch *= left
            out[i].shift = CGPoint(x: out[i].shift.x * left, y: out[i].shift.y * left)
            out[i].spin = (out[i].spin - rest) * left
        }
        return out
    }

    /// One gentle spring drawn down and let go, so nothing starts or stops at once.
    private static func swing() -> [CGFloat] {
        let dt = 1 / CGFloat(steps), o = 2 * CGFloat.pi / 0.38
        var p: CGFloat = 0, v: CGFloat = 0, out: [CGFloat] = []
        for i in 0..<steps {
            let t = CGFloat(i) * dt
            let goal = soft(t / 0.14) * (1 - soft((t - 0.2) / 0.14))
            v += dt * (o * o * (goal - p) - 2 * 0.62 * o * v)
            p += dt * v
            out.append(p * (1 - soft((t - 0.8) / 0.2)))
        }
        let deepest = out.max() ?? 1
        return out.map { $0 / deepest }
    }
}

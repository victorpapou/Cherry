import AppKit
import QuartzCore

/// While an agent reads a note its sheet goes round the agent's sign on a
/// leaning ring, slow in front and quick behind (owner 2026-12-19, tuned on a
/// prototype). Outlines are laid out ahead and played by Core Animation.
final class NoteOrbit: NSView {
    private static let reach: CGFloat = 48
    /// The ring rides 4 pt right of the plate's centre (owner 2026-12-19).
    private static let shift: CGFloat = 4
    private static let radius: CGFloat = 14, sheetScale: CGFloat = 0.84, eye: CGFloat = 60
    private static let look: CGFloat = 17 * .pi / 180, lean: CGFloat = 30 * .pi / 180
    /// Radians a second in front of the sign and behind it.
    private static let front: CGFloat = 1.3, back: CGFloat = 6.6
    private static let kick: CGFloat = 1.6
    private static let step: CGFloat = 1.0 / 120

    private struct Moment {
        var angle: CGFloat
        var onRing: CGFloat
        var sign: CGFloat
    }

    private let face = CAShapeLayer(), text = CAShapeLayer(), mask = CAShapeLayer()
    private let sheet = CALayer(), sign = CALayer(), sticker = CALayer()
    private var started: CFTimeInterval = 0
    private var entry: [Moment] = [], lap: [Moment] = []
    private(set) var isLeaving = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(around plate: NSRect, in host: NSView, sign image: NSImage) {
        super.init(frame: .zero)
        centre(on: plate)
        wantsLayer = true
        host.addSubview(self)
        guard let ground = layer else { return }
        let scale = host.window?.backingScaleFactor ?? 2
        var ink = CGColor(gray: 0.7, alpha: 1), paper = CGColor(gray: 1, alpha: 1)
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            ink = NSColor.tertiaryLabelColor.cgColor
            paper = NSColor.textBackgroundColor.cgColor
        }
        for (shape, width, fill) in [(face, 1, paper), (text, 1.1, nil), (mask, 0, CGColor.black)] as [(CAShapeLayer, CGFloat, CGColor?)] {
            shape.frame = bounds
            shape.fillColor = fill
            shape.strokeColor = width > 0 ? ink : nil
            shape.lineWidth = width
            shape.lineJoin = .round
            shape.lineCap = .round
            shape.contentsScale = scale
        }
        sheet.frame = bounds
        sheet.addSublayer(face)
        sheet.addSublayer(text)
        text.mask = mask
        sign.bounds = CGRect(origin: .zero, size: image.size)
        sign.position = CGPoint(x: bounds.midX + Self.shift, y: bounds.midY)
        // Owner 2026-12-19: two stacked shadows. A layer carries one shadow,
        // so they stack the way SwiftUI's .shadow() does — nested layers: the
        // holder has only the soft one, the sticker in it the tight one.
        sign.shadowOpacity = 0.10
        sign.shadowRadius = 1.5
        sign.shadowOffset = CGSize(width: 0, height: -1)
        sticker.frame = sign.bounds
        sticker.contents = image.layerContents(forContentsScale: scale * 2)
        sticker.contentsScale = scale * 2
        sticker.shadowOpacity = 0.10
        sticker.shadowRadius = 0.5
        sticker.shadowOffset = CGSize(width: 0, height: -1)
        sign.addSublayer(sticker)
        ground.addSublayer(sheet)
        ground.addSublayer(sign)
        // The sign comes up on the plate's middle and slides to its place.
        self.sign.add(Motion.slow.eased.animation("position.x", from: bounds.midX, to: bounds.midX + Self.shift),
                      forKey: "arrive")
        enter()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }

    func centre(on plate: NSRect) {
        let new = NSRect(x: plate.midX - Self.reach, y: plate.midY - Self.reach, width: Self.reach * 2, height: Self.reach * 2)
        if frame != new { frame = new }
    }

    // MARK: - Timing

    private static func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
    private static func soft(_ v: CGFloat) -> CGFloat {
        let u = clamp(v)
        return u * u * u * (u * (u * 6 - 15) + 10)
    }

    private static func speed(_ angle: CGFloat) -> CGFloat {
        (front + back) / 2 * (1 - (back - front) / (back + front) * cos(angle))
    }

    /// The sheet leaves with a push forward and up, then keeps the ring's time.
    private static func entering() -> [Moment] {
        let length = CGFloat(Motion.Time.orbitIn)
        func lift(_ u: CGFloat) -> CGFloat {
            func f(_ x: CGFloat) -> CGFloat { 1 - (1 + 6 * x) * exp(-6 * x) }
            return f(u) / f(1)
        }
        var angle: CGFloat = 0
        return (0...Int(length / step)).map { n in
            let t = CGFloat(n) * step
            if n > 0 {
                let ramp = soft(t / (length * 0.3)) * (1 + kick * exp(-pow((t - 0.2) / 0.16, 2)))
                angle += speed(angle) * ramp * step
            }
            return Moment(angle: angle, onRing: lift(clamp(t / (length * 0.8))), sign: soft(t / (length * 0.6)))
        }
    }

    /// One whole turn from `angle`.
    private static func turn(from angle: CGFloat) -> [Moment] {
        var out: [Moment] = [], a = angle
        while a < angle + 2 * .pi {
            out.append(Moment(angle: a, onRing: 1, sign: 1))
            a += speed(a + speed(a) * step / 2) * step
        }
        out.append(Moment(angle: angle + 2 * .pi, onRing: 1, sign: 1))
        return out
    }

    private func enter() {
        entry = Self.entering()
        lap = Self.turn(from: entry[entry.count - 1].angle)
        started = CACurrentMediaTime()
        play(lap, key: "lap", from: started + Motion.Time.orbitIn, repeats: true)
        play(entry, key: "entry", from: started, repeats: false)
    }

    /// Slows from wherever it is back into the plate's place.
    func leave(done: @escaping @MainActor () -> Void) {
        guard !isLeaving else { return }
        isLeaving = true
        let passed = CGFloat(CACurrentMediaTime() - started)
        let inEntry = passed < CGFloat(Motion.Time.orbitIn)
        let list = inEntry ? entry : lap
        let since = inEntry ? passed : (passed - CGFloat(Motion.Time.orbitIn))
        let n = max(0, Int(since / Self.step)) % (inEntry ? list.count : max(list.count - 1, 1))
        let now = list[min(n, list.count - 1)]
        let speed = inEntry ? (list[min(n + 1, list.count - 1)].angle - now.angle) / Self.step : Self.speed(now.angle)
        let length = CGFloat(Motion.Time.orbitOut)
        let end = 2 * .pi * ceil((now.angle + max(speed * length * 0.35, 1)) / (2 * .pi))
        let rise = min(speed * length, 3 * (end - now.angle))
        let frames = Int(length / Self.step)
        let way = (0...frames).map { i -> Moment in
            let u = CGFloat(i) / CGFloat(frames), s = u * u, c = s * u
            let angle = (2 * c - 3 * s + 1) * now.angle + (c - 2 * s + u) * rise + (-2 * c + 3 * s) * end
            return Moment(angle: angle, onRing: now.onRing * (1 - Self.soft(u)),
                          sign: now.sign * (1 - Self.soft((u - 0.3) / 0.7)))
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } }
        for layer in [sheet, face, text, mask, sign] { layer.removeAllAnimations() }
        play(way, key: "leave", from: CACurrentMediaTime(), repeats: false)
        CATransaction.commit()
    }

    // MARK: - Drawing ahead

    /// A point of the flat sheet at a moment: `onRing` 0 lies in the plate's
    /// place, 1 rides the ring. Also how far the ring has moved right.
    private static func place(_ p: CGPoint, _ m: Moment) -> CGPoint {
        let k = m.onRing
        guard k > 0 else { return p }
        let a = m.angle + p.x * sheetScale / radius
        let x = radius * sin(a), z = radius * cos(a), y = p.y * sheetScale
        let tipped = y * cos(look) - z * sin(look), near = 1 / (1 - (z * cos(look) + y * sin(look)) / eye)
        let ring = CGPoint(
            x: x * near * cos(lean) - tipped * near * sin(lean) + shift,
            y: x * near * sin(lean) + tipped * near * cos(lean)
        )
        return CGPoint(x: p.x + (ring.x - p.x) * k, y: p.y + (ring.y - p.y) * k)
    }

    private func play(_ moments: [Moment], key: String, from begin: CFTimeInterval, repeats: Bool) {
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let flat = NoteLanding.points(NoteLanding.Pose())
        func path(_ lines: [[CGPoint]], _ m: Moment, closed: Bool) -> CGPath {
            let path = CGMutablePath()
            for line in lines {
                path.addLines(between: line.map {
                    let p = Self.place($0, m)
                    return CGPoint(x: p.x + middle.x, y: p.y + middle.y)
                })
                if closed { path.closeSubpath() }
            }
            return path
        }
        let outlines = moments.map { path([flat], $0, closed: true) }
        let length = CFTimeInterval(moments.count - 1) * CFTimeInterval(Self.step)
        func animate(_ layer: CALayer, _ keyPath: String, _ values: [Any], discrete: Bool = false) {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.duration = length
            animation.beginTime = layer.convertTime(begin, from: nil)
            animation.repeatCount = repeats ? .infinity : 0
            // The entry holds its last frame only until the laps take over.
            animation.fillMode = key == "leave" ? .both : .backwards
            if repeats { animation.fillMode = .removed }
            animation.isRemovedOnCompletion = key != "leave"
            if discrete {
                animation.calculationMode = .discrete
                animation.keyTimes = (0...values.count).map { NSNumber(value: Double($0) / Double(values.count)) }
            }
            layer.add(animation, forKey: key + keyPath)
        }
        animate(face, "path", outlines)
        animate(mask, "path", outlines)
        animate(text, "path", moments.map { path(NoteLanding.lines, $0, closed: false) })
        animate(text, "opacity", moments.map { m in
            Float(Self.clamp((1 - m.onRing + m.onRing * cos(m.angle) - 0.1) / 0.35))
        })
        animate(sheet, "zPosition", moments.map { $0.onRing > 0.5 && cos($0.angle) < 0 ? -1 : 1 }, discrete: true)
        animate(sign, "transform.scale", moments.map(\.sign))
        animate(sign, "opacity", moments.map { Float($0.sign) })
    }
}

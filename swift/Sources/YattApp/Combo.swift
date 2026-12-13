import AppKit

/// An arcade's «COMBO ×N» over the help: chunky letters, a jolt, and jagged
/// lightning redrawn twelve times a second (owner 2026-12-14).
final class Combo: NSView {
    private static var shown: Combo?

    static func hit(from key: NSView) {
        guard !key.visibleRect.isEmpty, let ground = key.window?.contentView else { return }
        let combo = shown?.superview === ground ? shown! : Combo(frame: ground.bounds)
        if combo.superview == nil {
            ground.addSubview(combo)
            shown = combo
        }
        combo.strike(at: ground.convert(NSPoint(x: key.bounds.midX, y: key.bounds.midY), from: key))
    }

    private var count = 0
    private var from = NSPoint.zero
    /// Frames since the last strike.
    private var age = 0
    private var clock: Timer?
    private static let life = 24

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func strike(at point: NSPoint) {
        count += 1
        age = 0
        from = point
        needsDisplay = true
        guard clock == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func step() {
        age += 1
        needsDisplay = true
        guard age >= Self.life else { return }
        clock?.invalidate()
        clock = nil
        removeFromSuperview()
        Self.shown = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let middle = NSPoint(x: bounds.midX, y: bounds.midY)
        let fade: CGFloat = age > Self.life - 5 ? CGFloat(Self.life - age) / 5 : 1
        if !calm, age < 7 {
            bolt(from: from, to: NSPoint(x: middle.x + .random(in: -40...40), y: middle.y), fade)
            for _ in 0..<min(count, 6) {
                let turn = CGFloat.random(in: 0...(2 * .pi)), far = CGFloat.random(in: 70...150)
                bolt(from: middle, to: NSPoint(x: middle.x + cos(turn) * far * 1.4, y: middle.y + sin(turn) * far), fade)
            }
            // Square sparks flying off the key.
            NSColor.systemYellow.withAlphaComponent(fade).setFill()
            for n in 0..<10 {
                let turn = CGFloat(n) / 10 * 2 * .pi, far = CGFloat(8 + age * 7)
                NSRect(x: from.x + cos(turn) * far - 2, y: from.y + sin(turn) * far - 2, width: 4, height: 4).fill()
            }
        }
        // It slams in big and jolts for a few frames.
        let size = (34 + min(CGFloat(count), 10) * 3) * (calm || age > 1 ? 1 : age == 0 ? 1.6 : 1.2)
        let jolt: CGFloat = !calm && age < 5 ? CGFloat(5 - age) : 0
        let at = NSPoint(x: middle.x + .random(in: -jolt...jolt), y: middle.y + .random(in: -jolt...jolt))
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .black)
        let slant = NSAffineTransform()
        slant.translateX(by: at.x, yBy: at.y)
        slant.rotate(byDegrees: calm ? 0 : count % 2 == 0 ? 5 : -5)
        NSGraphicsContext.saveGraphicsState()
        slant.concat()
        func word(_ color: NSColor, _ dx: CGFloat, _ dy: CGFloat) {
            let text = NSAttributedString(string: "COMBO ×\(count)", attributes: [
                .font: font, .foregroundColor: color.withAlphaComponent(fade),
            ])
            let box = text.size()
            text.draw(at: NSPoint(x: -box.width / 2 + dx, y: -box.height / 2 + dy))
        }
        // A blocky outline and a drop shadow, pixel by pixel.
        for dx in [-3, 0, 3] as [CGFloat] {
            for dy in [-3, 0, 3] as [CGFloat] { word(.black, dx, dy) }
        }
        word(.systemRed, 4, -5)
        word(age % 2 == 0 ? .systemYellow : .systemOrange, 0, 0)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func bolt(from a: NSPoint, to b: NSPoint, _ fade: CGFloat) {
        let path = NSBezierPath()
        path.move(to: a)
        for n in 1..<7 {
            let t = CGFloat(n) / 7
            path.line(to: NSPoint(
                x: a.x + (b.x - a.x) * t + .random(in: -14...14), y: a.y + (b.y - a.y) * t + .random(in: -14...14)
            ))
        }
        path.line(to: b)
        path.lineJoinStyle = .miter
        for (color, width) in [(NSColor.black, 7.0), (.systemYellow, 4.0), (.white, 1.5)] {
            color.withAlphaComponent(fade).setStroke()
            path.lineWidth = width
            path.stroke()
        }
    }
}

import AppKit

/// The menu bar's sign, one colour (a template image, owner 2026-12-14): a
/// circle that fills like a pie as the pomodoro goes, or a dial with two hands
/// for the stopwatch. Between two states the logo's tail goes round it and
/// hides behind; a click makes it nod (owner 2026-12-24).
// CUSTOM-VIEW: AppKit has no control for a progress disc inside an
// NSStatusItem — the sign is drawn into an NSImage.
enum TomatoIcon {
    enum Face: Equatable {
        /// How much of the phase has passed, 0…1.
        case pie(CGFloat)
        /// Time on the stopwatch, hours.
        case watch(CGFloat)
    }

    enum Stage {
        /// `nod` is the tilt towards the menu, 0…1 (a little under 0 on its way back).
        case rest(nod: CGFloat)
        /// On the way from `old`, `time` 0…1; at launch the tail starts at the logo's place.
        case turn(from: Face, time: CGFloat, launch: Bool)
    }

    /// `paused` 0…1 lets the filling show through.
    static func image(_ face: Face, paused: CGFloat, stage: Stage) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return true }
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.scaleBy(x: scale, y: scale)
            // The sign wipes only its own ink.
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setFillColor(.black)
            cg.setStrokeColor(.black)
            switch stage {
            case .rest(let nod): rest(cg, face, paused: paused, nod: nod)
            case .turn(let old, let time, let launch):
                turn(cg, from: old, to: face, paused: paused, time: time, launch: launch)
            }
            cg.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Room for the tail above the circle; the lowest menu bar is 22.
    private static let size = NSSize(width: 24, height: 22)
    /// The tail at its highest just fits that height.
    private static let scale: CGFloat = 0.96
    private static let radius: CGFloat = 8, line: CGFloat = 1.5
    private static let inner = radius - line
    /// The circle is the end of a puck this thick, tipped this far (radians).
    private static let thick: CGFloat = 5, tilt: CGFloat = 0.68
    /// The long hand goes round in an hour, the short one in a minute.
    private static let long: CGFloat = 4.8, short: CGFloat = 2.9

    private static func disc(_ x: CGFloat, _ y: CGFloat, at middle: CGFloat = 0) -> CGRect {
        CGRect(x: -x, y: middle - y, width: 2 * x, height: 2 * y)
    }

    private static func rest(_ cg: CGContext, _ face: Face, paused: CGFloat, nod: CGFloat) {
        let angle = tilt * nod
        cg.translateBy(x: 0, y: -2 * angle)
        let high = radius * cos(angle), side = thick * sin(angle), middle = -side / 2
        cg.fillEllipse(in: disc(radius, high, at: middle))
        if abs(side) > 0.001 {
            cg.fillEllipse(in: disc(radius, high, at: middle + side))
            cg.fill(CGRect(x: -radius, y: min(middle, middle + side), width: 2 * radius, height: abs(side)))
        }
        cg.translateBy(x: 0, y: middle)
        dial(cg, face, hole: inner, squeeze: (high - line) / inner, ink: 1 - 0.65 * paused, clips: false)
    }

    /// Cuts the dial out of the solid circle and puts its face in. The face
    /// lies flat on it, but the hands stay as thick as ever.
    private static func dial(
        _ cg: CGContext, _ face: Face, hole: CGFloat, squeeze: CGFloat = 1, ink: CGFloat, clips: Bool
    ) {
        guard hole > 0.01 else { return }
        let opening = disc(hole, hole * squeeze)
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setBlendMode(.destinationOut)
        switch face {
        case .pie(let done):
            // The whole of it as far as the pause lets through, then what is left of the phase.
            if ink < 1 {
                cg.setAlpha(1 - ink)
                cg.fillEllipse(in: opening)
                cg.setAlpha(1)
            }
            if done >= 1 { return }
            if done > 0 {
                let rest = CGMutablePath()
                rest.move(to: .zero)
                rest.addArc(
                    center: .zero, radius: 2 * radius, startAngle: .pi / 2 - 2 * .pi * done,
                    endAngle: .pi / 2 - 2 * .pi, clockwise: true, transform: .identity
                )
                rest.closeSubpath()
                var flat = CGAffineTransform(scaleX: 1, y: squeeze)
                cg.addPath(rest.copy(using: &flat) ?? rest)
                cg.clip()
            }
            cg.fillEllipse(in: opening)
        case .watch(let hours):
            cg.fillEllipse(in: opening)
            if clips {
                cg.addEllipse(in: opening)
                cg.clip()
            }
            cg.setBlendMode(.normal)
            cg.setAlpha(ink)
            cg.setLineWidth(line)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            // One stroke, so that they do not double where they meet.
            func tip(_ length: CGFloat, _ turns: CGFloat) -> CGPoint {
                CGPoint(x: length * sin(2 * .pi * turns), y: length * cos(2 * .pi * turns) * squeeze)
            }
            cg.move(to: tip(long, hours))
            cg.addLine(to: .zero)
            cg.addLine(to: tip(short, hours * 60))
            cg.strokePath()
        }
    }

    // MARK: - The turn

    private static func turn(
        _ cg: CGContext, from old: Face, to new: Face, paused: CGFloat, time: CGFloat, launch: Bool
    ) {
        let moments = launch ? TomatoTurn.launch : TomatoTurn.round
        let now = TomatoTurn.at(time, of: moments), opening = TomatoTurn.opening(of: moments)
        cg.translateBy(x: now.shift.x, y: now.shift.y)
        cg.rotate(by: TomatoTurn.axis)
        cg.scaleBy(x: 1 + now.stretch, y: 1 - now.stretch)
        cg.rotate(by: -TomatoTurn.axis)
        let tail = TomatoTail.frame(at: now.angle)
        if time >= opening {
            // The new state comes out of the middle, still carried round a little.
            let left = 1 - min((time - opening) / 0.34, 1)
            cg.fillEllipse(in: disc(radius, radius))
            cg.saveGState()
            cg.rotate(by: now.spin)
            dial(cg, new, hole: inner * (1 - left * left * left), ink: 1 - 0.65 * paused, clips: true)
            cg.restoreGState()
        } else if let tail {
            cg.addPath(tail.circle)
            cg.fillPath(using: .evenOdd)
        } else {
            // The old state fills up before the tail comes.
            let full = launch ? 1 : TomatoTurn.soft(time / 0.17)
            cg.fillEllipse(in: disc(radius, radius))
            if full < 1 {
                let ink = 1 - 0.65 * paused * (1 - full)
                switch old {
                case .pie(let done): dial(cg, .pie(done + (1 - done) * full), hole: inner, ink: ink, clips: false)
                case .watch: dial(cg, old, hole: inner * (1 - full), ink: ink, clips: true)
                }
            }
        }
        if let tail {
            cg.addPath(tail.tail)
            cg.fillPath(using: .evenOdd)
        }
    }
}

/// The tail's outlines, unpacked once.
enum TomatoTail {
    struct Frame {
        let circle: CGPath
        let tail: CGPath
    }

    static func frame(at angle: CGFloat) -> Frame? {
        let i = Int(angle.rounded()) - TomatoTailData.first
        return frames.indices.contains(i) ? frames[i] : nil
    }

    // Written once here and only read after.
    nonisolated(unsafe) private static let frames: [Frame?] = {
        let bytes = [UInt8](Data(base64Encoded: TomatoTailData.base64, options: .ignoreUnknownCharacters) ?? Data())
        var at = 0
        func pair() -> UInt16 {
            defer { at += 2 }
            return UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
        }
        func group() -> CGPath {
            let path = CGMutablePath()
            let loops = bytes[at]
            at += 1
            for _ in 0..<loops {
                let points = (0..<pair()).map { _ in
                    let x = Int16(bitPattern: pair()), y = Int16(bitPattern: pair())
                    return CGPoint(x: CGFloat(x) / 2000, y: CGFloat(y) / 2000)
                }
                path.addLines(between: points)
                path.closeSubpath()
            }
            return path
        }
        return (TomatoTailData.first...TomatoTailData.last).map { _ in
            guard at < bytes.count else { return nil }
            let frame = Frame(circle: group(), tail: group())
            return frame.tail.isEmpty ? nil : frame
        }
    }()
}

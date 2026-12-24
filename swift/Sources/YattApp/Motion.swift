import AppKit
import QuartzCore

/// The motion engine of the v1 popover, ported one to one from
/// `crates/yatt-macos/src/animation/` (law.rs, clock.rs, value.rs, tuning.rs).
/// A value with a velocity chases a target on a 120 Hz clock; the presets
/// are the v1 numbers, measured from the reference recording.

/// Where a value is and how fast it goes (v1 `law.rs State`).
struct MotionState: Equatable {
    var x: Double = 0
    var v: Double = 0
}

/// Moves a state toward a target over time (v1 `law.rs Law`).
protocol MotionLaw {
    /// Advances `s` toward `target` by `dt` seconds.
    func step(_ s: inout MotionState, target: Double, dt: Double)
    /// Close enough to `target` and slow enough to stop ticking.
    func settled(_ s: MotionState, target: Double) -> Bool
}

extension MotionLaw {
    func settled(_ s: MotionState, target: Double) -> Bool {
        abs(s.x - target) < 1e-3 && abs(s.v) < 1e-2
    }
}

/// A damped spring: mass, stiffness and damping (v1 `law.rs Spring`).
struct Spring: MotionLaw {
    let mass: Double
    let stiffness: Double
    let damping: Double

    func step(_ s: inout MotionState, target: Double, dt: Double) {
        // Fixed substeps of semi-implicit Euler: stable for the stiffest preset.
        let sub = 1.0 / 2000.0
        let n = Int(max((dt / sub).rounded(.up), 1))
        let h = dt / Double(n)
        for _ in 0..<n {
            let a = (-stiffness * (s.x - target) - damping * s.v) / mass
            s.v += a * h
            s.x += s.v * h
        }
    }
}

/// One spring on the way up, another on the way down: a menu opens on `up`
/// and shuts on `down`, chosen by where the target lies (v1 `Directional`).
struct DirectionalLaw: MotionLaw {
    let up: Spring
    let down: Spring
    /// Targets at or above this go `up`.
    let split: Double

    func step(_ s: inout MotionState, target: Double, dt: Double) {
        if target >= split {
            up.step(&s, target: target, dt: dt)
        } else {
            down.step(&s, target: target, dt: dt)
        }
    }
}

/// No motion: the value is at its target at once (Reduce Motion, v1 `Instant`).
struct InstantLaw: MotionLaw {
    func step(_ s: inout MotionState, target: Double, dt: Double) {
        s = MotionState(x: target, v: 0)
    }
}

/// Runs evenly to its target in `seconds`: for a motion worked out ahead,
/// which carries its own forces.
struct EvenLaw: MotionLaw {
    let seconds: Double

    func step(_ s: inout MotionState, target: Double, dt: Double) {
        let left = target - s.x, go = dt / seconds
        s.x = abs(left) <= go ? target : s.x + (left > 0 ? go : -go)
    }
}

/// The frame callbacks: get the seconds since the last frame, say whether
/// they want more frames (v1 `clock.rs Tick`).
typealias ClockTick = (Double) -> Bool

/// Calls back once a screen frame, in step with the screen: a free-running
/// 120 Hz timer beat against the refresh and what moved by it trembled. It is
/// the screen's link, not a view's (a view's did not fire on every Mac in v1),
/// and should it fall silent all the same, a timer takes over.
@MainActor
final class Frames: NSObject {
    private let rate: Float
    private let step: () -> Void
    private var link: CADisplayLink?
    private var timer: Timer?
    private var fired = false

    init(rate: Float = 120, step: @escaping () -> Void) {
        self.rate = rate
        self.step = step
        super.init()
        if let link = NSScreen.main?.displayLink(target: self, selector: #selector(linked)) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: max(rate, 60), preferred: rate)
            link.add(to: .main, forMode: .common)
            self.link = link
            // Watches the link: silent for a quarter second, it is replaced.
            every(0.25) { $0.watch() }
        } else {
            beat()
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }

    @objc private func linked() {
        fired = true
        step()
    }

    private func watch() {
        if !fired {
            stop()
            beat()
        }
        fired = false
    }

    private func beat() {
        every(1.0 / Double(rate)) { $0.step() }
    }

    private func every(_ interval: TimeInterval, _ body: @escaping @MainActor (Frames) -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                body(self)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

/// What ticks the motions (v1 `clock.rs DisplayClock`), on the screen's
/// frames. It keeps going while the mouse drags or a menu tracks, and is torn
/// down when nothing moves.
@MainActor
final class DisplayClock {
    private var ticks: [ClockTick] = []
    private var last: Double = 0
    private var frames: Frames?

    func run(_ tick: @escaping ClockTick) {
        ticks.append(tick)
        ensureFrames()
    }

    private func ensureFrames() {
        if frames != nil { return }
        // Time at rest is not the motion's: counted, it made the first frame a
        // leap of 33 ms, and short fades blinked (owner 2026-12-23).
        last = 0
        // The link keeps `Frames` alive until stopped, so it is stopped.
        frames = Frames { [weak self] in
            guard let self else { return }
            self.frame()
            if self.ticks.isEmpty {
                self.frames?.stop()
                self.frames = nil
            }
        }
    }

    private func frame() {
        let now = CACurrentMediaTime()
        // Take the ticks out: a tick may start another motion on this clock.
        let ticks = self.ticks
        self.ticks = []
        let last = self.last
        self.last = now
        var dt = last > 0 ? min(max(now - last, 1.0 / 240.0), 1.0 / 30.0) : 1.0 / 120.0
        // Development aid: `YATT_SLOW=n` runs every motion n times slower.
        if let slow = Double(ProcessInfo.processInfo.environment["YATT_SLOW"] ?? ""), slow > 0 {
            dt /= slow
        }
        var survivors: [ClockTick] = []
        for tick in ticks where tick(dt) {
            survivors.append(tick)
        }
        // New ticks started during this frame come after the survivors.
        self.ticks.append(contentsOf: survivors)
    }
}

/// An animated number (v1 `value.rs Animated`): it follows its law toward
/// its target on its clock and hands every frame's value to its binding.
@MainActor
final class Animated {
    private final class Shared {
        var state = MotionState()
        var target = 0.0
        var running = false
        var cancelled = false
        let law: MotionLaw
        let apply: (Double) -> Void
        var done: (() -> Void)?

        init(law: MotionLaw, apply: @escaping (Double) -> Void) {
            self.law = law
            self.apply = apply
        }
    }

    private let shared: Shared
    private let clock: DisplayClock

    /// Starts at `x`, moves by `law` on `clock`, and shows each value through
    /// `apply`. Reduce Motion swaps the law for `InstantLaw` (as in v1).
    init(clock: DisplayClock, law: MotionLaw, x: Double, apply: @escaping (Double) -> Void) {
        let law: MotionLaw =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? InstantLaw() : law
        self.shared = Shared(law: law, apply: apply)
        self.clock = clock
        shared.state = MotionState(x: x, v: 0)
        shared.target = x
        apply(x)
    }

    var value: Double { shared.state.x }

    /// Lets go for good: nothing more is applied, `done` is never told. A
    /// value put by hand after this stays where it was put.
    func cancel() {
        shared.cancelled = true
        shared.done = nil
    }

    /// Jumps to `x` with no motion.
    func set(_ x: Double) {
        shared.target = x
        shared.state = MotionState(x: x, v: 0)
        shared.apply(x)
    }

    /// Sends the value toward `x`, keeping its velocity (a reversal mid-way
    /// turns smoothly). `done` runs once it lands, unless sent elsewhere first.
    func to(_ x: Double, done: (() -> Void)? = nil) {
        shared.target = x
        shared.done = done
        if shared.running { return }
        shared.running = true
        let shared = self.shared
        clock.run { dt in
            if shared.cancelled { return false }
            var st = shared.state
            let target = shared.target
            shared.law.step(&st, target: target, dt: dt)
            let landed = shared.law.settled(st, target: target)
            if landed {
                st = MotionState(x: target, v: 0)
            }
            shared.state = st
            shared.apply(st.x)
            if landed {
                shared.running = false
                let done = shared.done
                shared.done = nil
                done?()
            }
            return !landed
        }
    }
}

extension Spring {
    /// How far along an eased spring from rest is after `t` of a run of `run`
    /// seconds, stretched to arrive exactly: no tail left to cut off.
    func part(_ t: Double, of run: Double) -> Double {
        func gone(_ t: Double) -> Double {
            let x = (stiffness / mass).squareRoot() * t
            return 1 - (1 + x) * exp(-x)
        }
        return gone(min(max(t, 0), run)) / gone(run)
    }

    /// The same spring for Core Animation to drive.
    func animation(_ keyPath: String, from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = mass
        animation.stiffness = stiffness
        animation.damping = damping
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        return animation
    }
}

/// Every motion in the app is picked from here, by feel: how fast, and how
/// springy (owner 2026-12-13). `Motion.normal.bouncy1`; no numbers at the
/// call site. The values are v1's `tuning.rs`, rounded onto this grid.
enum Motion {
    /// A spring speed: its stiffness. The damping follows from the bounce.
    struct Speed {
        let stiffness: Double

        private func spring(_ damping: Double) -> Spring {
            Spring(mass: 1, stiffness: stiffness, damping: 2 * damping * stiffness.squareRoot())
        }
        /// No bounce at all.
        var eased: Spring { spring(1) }
        /// A hint of give at the end.
        var bouncy1: Spring { spring(0.9) }
        /// A visible overshoot.
        var bouncy2: Spring { spring(0.8) }
        /// A playful jump.
        var bouncy3: Spring { spring(0.55) }
    }

    /// About 0.1 s: hovers, dragging, re-ordering.
    static let faster = Speed(stiffness: 2000)
    /// About 0.2 s: fades, closing.
    static let fast = Speed(stiffness: 900)
    /// About 0.25 s: the default.
    static let normal = Speed(stiffness: 710)
    /// About 0.3 s: things that come, go or travel.
    static let slow = Speed(stiffness: 420)
    /// About 0.45 s: for show.
    static let slower = Speed(stiffness: 225)

    /// The same five steps in seconds, for what a spring cannot drive.
    enum Time {
        /// A note's sheet flying in and twisting off.
        static let noteLand: CFTimeInterval = 1.1
        static let noteFall: CFTimeInterval = 0.6
        /// The sheet going up into its ring round the agent's sign, and back.
        static let orbitIn: CFTimeInterval = 0.7
        static let orbitOut: CFTimeInterval = 0.7
        static let faster = 0.1
        static let fast = 0.2
        static let normal = 0.25
        static let slow = 0.4
        static let slower = 0.55
        /// A button coming and going, swap and all.
        static let presenceIn = 0.3
        static let presenceOut = 0.28
        /// One pass of the shimmer over a task an agent is at.
        static let sweep = 1.4
        /// One round of a spinning ring.
        static let turn = 0.8
        /// An icon's plate swelling, then settling back.
        static let swellUp = 0.18
        static let swellDown = 0.45
        /// An app's icon hopping as it is picked, as the Dock's does.
        static let hop = 0.55
        /// The least a working indicator turns before it gives way to the result.
        static let minSpin = 0.6
        /// The logo's tail going round the menu bar's circle, and its nod.
        static let tailTurn = 1.0
        static let nod = 1.0
        /// A symbol replacing another, start to rest.
        static let symbolSwap = 0.5
    }

    /// A line too long for its place runs round: points per second, the
    /// rest before each round (s), the space before it comes again (pt) and
    /// how far its edges melt (pt) — as far as a tab's name melts.
    enum Marquee {
        static let speed: CGFloat = 30
        static let pause = 2.0
        static let gap: CGFloat = 32
        static let fade: CGFloat = 32
    }

    /// Specks adrift around something that asks for a click: how many, how
    /// long one loop takes (s), how far it floats in that time (pt).
    enum Dust {
        static let count = 16
        static let period: CFTimeInterval = 3.6
        static let drift: CGFloat = 5
        /// A speck's width, anything in between (pt).
        static let size: ClosedRange<CGFloat> = 0.6...1.5
        /// How much the white specks show on a light and a dark ground.
        static let lightOpacity: Float = 0.62
        static let darkOpacity: Float = 0.36
    }
}

/// A spring for values in points: it stops once no one could see it move.
struct PointSpring: MotionLaw {
    let spring: Spring

    func step(_ s: inout MotionState, target: Double, dt: Double) {
        spring.step(&s, target: target, dt: dt)
    }

    func settled(_ s: MotionState, target: Double) -> Bool {
        abs(s.x - target) < 0.3 && abs(s.v) < 5
    }
}

/// One-line springs for views (owner 2026-12-12: nothing changes abruptly).
/// A value sent again while it is moving keeps its velocity and turns.
@MainActor
enum Glide {
    private struct Key: Hashable {
        let owner: ObjectIdentifier
        let name: String
    }

    private static let clock = DisplayClock()
    private static var live: [Key: Animated] = [:]

    /// `from` counts only when the value is not already moving.
    static func value(
        _ owner: AnyObject, _ name: String, from: CGFloat, to target: CGFloat,
        law: MotionLaw, apply: @escaping (CGFloat) -> Void, done: (() -> Void)? = nil
    ) {
        let key = Key(owner: ObjectIdentifier(owner), name: name)
        let value = live[key]
            ?? Animated(clock: clock, law: law, x: Double(from)) { apply(CGFloat($0)) }
        live[key] = value
        value.to(Double(target)) {
            live[key] = nil
            done?()
        }
    }

    static func isMoving(_ owner: AnyObject, _ name: String) -> Bool {
        live[Key(owner: ObjectIdentifier(owner), name: name)] != nil
    }

    /// Drops the motion where it is, its end never told.
    static func stop(_ owner: AnyObject, _ name: String) {
        live.removeValue(forKey: Key(owner: ObjectIdentifier(owner), name: name))?.cancel()
    }

    static func isMoving(_ view: NSView) -> Bool {
        live[Key(owner: ObjectIdentifier(view), name: "x")] != nil
    }

    /// Едет ли ещё по y: стопки тостов двигаются только вертикально.
    static func isMovingY(_ view: NSView) -> Bool {
        live[Key(owner: ObjectIdentifier(view), name: "y")] != nil
    }

    /// Puts the view there now, taking it off whatever it was doing along x:
    /// for what is carried by the hand.
    static func hold(_ view: NSView, x: CGFloat, width: CGFloat) {
        live[Key(owner: ObjectIdentifier(view), name: "x")]?.set(x)
        live[Key(owner: ObjectIdentifier(view), name: "w")]?.set(width)
        view.frame = NSRect(x: x, y: view.frame.minY, width: width, height: view.frame.height)
    }

    /// Moves and resizes along x as one: both edges arrive together.
    static func span(_ view: NSView, x: CGFloat, width: CGFloat, spring: Spring) {
        let law = PointSpring(spring: spring)
        value(view, "x", from: view.frame.minX, to: x, law: law, apply: {
            view.setFrameOrigin(NSPoint(x: $0, y: view.frame.minY))
        })
        value(view, "w", from: view.frame.width, to: width, law: law, apply: {
            view.setFrameSize(NSSize(width: $0, height: view.frame.height))
            view.layoutSubtreeIfNeeded()
        })
    }

    /// Fades a view; appearing and vanishing give no bounce.
    static func alpha(
        _ view: NSView, to target: CGFloat, law: Spring = Motion.normal.eased, done: (() -> Void)? = nil
    ) {
        value(view, "alpha", from: view.alphaValue, to: target, law: law, apply: {
            view.alphaValue = min(max($0, 0), 1)
        }, done: done)
    }

    /// Position and size together, for plates that move and change shape.
    static func frame(_ view: NSView, to rect: NSRect, spring: Spring) {
        origin(view, to: rect.origin, spring: spring)
        let law = PointSpring(spring: spring)
        value(view, "fw", from: view.frame.width, to: rect.width, law: law, apply: {
            view.setFrameSize(NSSize(width: $0, height: view.frame.height))
            view.layoutSubtreeIfNeeded()
        })
        value(view, "fh", from: view.frame.height, to: rect.height, law: law, apply: {
            view.setFrameSize(NSSize(width: view.frame.width, height: $0))
            view.layoutSubtreeIfNeeded()
        })
    }

    static func origin(
        _ view: NSView, to point: NSPoint, spring: Spring = Motion.faster.bouncy1, done: (() -> Void)? = nil
    ) {
        let law = PointSpring(spring: spring)
        var left = 2
        let landed = {
            left -= 1
            if left == 0 { done?() }
        }
        value(view, "x", from: view.frame.minX, to: point.x, law: law, apply: {
            view.setFrameOrigin(NSPoint(x: $0, y: view.frame.minY))
        }, done: landed)
        value(view, "y", from: view.frame.minY, to: point.y, law: law, apply: {
            view.setFrameOrigin(NSPoint(x: view.frame.minX, y: $0))
        }, done: landed)
    }
}

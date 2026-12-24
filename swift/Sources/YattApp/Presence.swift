import AppKit
import YattUI
import QuartzCore

/// The one way a button comes and goes: it grows from a touch smaller, fades
/// and sharpens, and leaves the same way. Only its drawing moves — the frame,
/// and so the place it holds, stays. Turned round midway it goes on from what
/// is seen. Gone, it is `isHidden`: no clicks, nothing for VoiceOver. Its
/// own `alphaValue` (hover, disabled) is never touched.
@MainActor
enum Presence {
    private final class State {
        var shown: Bool
        /// Counts the changes: a motion's end acts only if none came after.
        var turn = 0
        var moving = false
        /// A glass button's way: 0 gone, 1 there.
        var drive: Animated?
        init(shown: Bool) { self.shown = shown }
    }

    private static let table = NSMapTable<NSView, State>.weakToStrongObjects()
    private static let small: CGFloat = 0.9
    private static let soft: CGFloat = 3
    private static let clock = DisplayClock()
    private static let keys = ["transform", "opacity", "filters.presence.inputRadius"]

    /// `done` comes once it has settled so, and not at all if turned round first.
    static func set(_ view: NSView, shown: Bool, animated: Bool = true, done: (() -> Void)? = nil) {
        let state = table.object(forKey: view) ?? State(shown: !view.isHidden)
        table.setObject(state, forKey: view)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // A bar item just unhidden has its view in no window until the next
        // turn of the loop: coming then, not at once.
        if animated, shown, !still, view.window == nil, view.superview != nil, view.isHidden || !state.shown {
            state.shown = true
            state.turn += 1
            state.moving = false
            state.drive?.cancel()
            state.drive = nil
            view.isHidden = true
            let turn = state.turn
            DispatchQueue.main.async { [weak view] in
                MainActor.assumeIsolated {
                    guard let view, state.turn == turn else { return }
                    set(view, shown: true, animated: view.window != nil, done: done)
                }
            }
            return
        }
        // Asked to stand as it is already going to: the motion runs on.
        if !animated, state.moving, state.shown == shown, view.window != nil, done == nil { return }
        let calm = !animated || view.window == nil || still
        // Already so, or already on the way there.
        if !calm, state.shown == shown, state.moving || view.isHidden != shown {
            if !state.moving { done?() }
            return
        }
        state.shown = shown
        state.turn += 1
        if let glass = view as? GlassButton {
            drive(glass, state, calm: calm, done: done)
            return
        }
        guard !calm else {
            rest(view, state)
            done?()
            return
        }
        view.wantsLayer = true
        view.isHidden = false
        guard let layer = view.layer else {
            rest(view, state)
            done?()
            return
        }
        let seen = state.moving ? layer.presentation() : nil
        let now = keys.map { seen?.value(forKeyPath: $0) }
        state.moving = true
        let turn = state.turn
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak view] in
            MainActor.assumeIsolated {
                guard let view, state.turn == turn else { return }
                rest(view, state)
                done?()
            }
        }
        // About the middle, whatever the layer's anchor.
        let dx = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * view.bounds.height
        var scaled = CATransform3DMakeTranslation(dx, dy, 0)
        scaled = CATransform3DScale(scaled, small, small, 1)
        scaled = CATransform3DTranslate(scaled, -dx, -dy, 0)
        let away = NSValue(caTransform3D: scaled), here = NSValue(caTransform3D: CATransform3DIdentity)
        let ink = view.alphaValue
        var moves: [(String, Any, Any)] = [
            (keys[0], shown ? away : here, shown ? here : away),
            (keys[1], shown ? 0 : ink, shown ? ink : 0),
        ]
        // A filter over system glass breaks its backdrop: glass goes sharp.
        if !holdsGlass(view) {
            view.layerUsesCoreImageFilters = true
            let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0])
            filter?.name = "presence"
            layer.filters = filter.map { [$0] }
            moves.append((keys[2], shown ? soft : 0, shown ? 0 : soft))
        }
        let law = Motion.normal.eased
        for (index, (key, from, to)) in moves.enumerated() {
            let animation = CASpringAnimation(keyPath: key)
            animation.mass = law.mass
            animation.stiffness = law.stiffness
            animation.damping = law.damping
            animation.fromValue = now[index] ?? from
            animation.toValue = to
            animation.duration = animation.settlingDuration
            // Held at the end until `rest` takes over: no frame of the old look.
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "presence.\(key)")
        }
        CATransaction.commit()
    }

    /// Glass is not moved by a layer's transform: one spring hands each frame
    /// its size and its fade, and turns round with its speed.
    private static func drive(_ view: GlassButton, _ state: State, calm: Bool, done: (() -> Void)?) {
        let apply = { [weak view] (part: Double) in
            guard let view else { return }
            view.presenceScale = small + (1 - small) * CGFloat(part)
            view.alphaValue = min(max(CGFloat(part), 0), 1)
        }
        let target: Double = state.shown ? 1 : 0
        let spring = state.drive ?? Animated(clock: clock, law: Motion.normal.eased, x: view.isHidden ? 0 : 1, apply: apply)
        state.drive = spring
        guard !calm else {
            spring.cancel()
            state.drive = nil
            apply(target)
            rest(view, state)
            done?()
            return
        }
        view.isHidden = false
        state.moving = true
        spring.to(target) { [weak view] in
            guard let view else { return }
            state.drive = nil
            rest(view, state)
            // Full again while unseen: whoever unhides it finds it whole.
            apply(1)
            done?()
        }
    }

    /// The end of it: shown as it is, or hidden.
    private static func rest(_ view: NSView, _ state: State) {
        state.moving = false
        view.isHidden = !state.shown
        guard let layer = view.layer else { return }
        for key in keys { layer.removeAnimation(forKey: "presence.\(key)") }
        if layer.filters?.contains(where: { ($0 as? CIFilter)?.name == "presence" }) == true {
            layer.filters = nil
        }
    }

    private static func holdsGlass(_ view: NSView) -> Bool {
        if #available(macOS 26.0, *), view is NSGlassEffectView { return true }
        return view is NSVisualEffectView || view.subviews.contains(where: holdsGlass)
    }
}

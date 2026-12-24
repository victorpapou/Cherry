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
        init(shown: Bool) { self.shown = shown }
    }

    private static let table = NSMapTable<NSView, State>.weakToStrongObjects()
    private static let small: CGFloat = 0.9
    private static let soft: CGFloat = 7
    private static let keys = ["transform", "opacity", "filters.presence.inputRadius"]

    /// The system's two asks, swappable so tests can stand in for them.
    static var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var reducesTransparency = { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }

    /// `done` comes once it has settled so, and not at all if turned round first.
    static func set(_ view: NSView, shown: Bool, animated: Bool = true, done: (() -> Void)? = nil) {
        let state = table.object(forKey: view) ?? State(shown: !view.isHidden)
        table.setObject(state, forKey: view)
        let still = reducesMotion()
        // A bar item just unhidden has its view in no window until the next
        // turn of the loop: coming then, not at once.
        if animated, shown, !still, view.window == nil, view.superview != nil, view.isHidden || !state.shown {
            state.shown = true
            state.turn += 1
            state.moving = false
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
        // Sent away before it ever came: it simply stays unseen.
        if !shown, view.isHidden, !state.moving {
            state.shown = false
            state.turn += 1
            done?()
            return
        }
        // Asked to stand as it is already going to: the motion runs on.
        if !animated, state.moving, state.shown == shown, view.window != nil, done == nil { return }
        // Glass made solid by «Reduce transparency» looks unlike the stand-in:
        // the swap would show, so it comes and goes at once.
        let solid = view is GlassButton && reducesTransparency()
        let calm = !animated || view.window == nil || still || solid
        // Already so, or already on the way there.
        if !calm, state.shown == shown, state.moving || view.isHidden != shown {
            if !state.moving { done?() }
            return
        }
        state.shown = shown
        state.turn += 1
        guard !calm else {
            rest(view, state)
            done?()
            return
        }
        view.wantsLayer = true
        view.isHidden = false
        // Glass flies as its stand-in; anything else as itself.
        view.layerUsesCoreImageFilters = true
        let glass = view as? GlassButton
        guard let layer = glass.map({ $0.liftPresencePlane(coming: shown) }) ?? view.layer else {
            rest(view, state)
            done?()
            return
        }
        let seen = state.moving ? layer.presentation() : nil
        // Turned round before the first frame there is nothing seen yet: it
        // goes from where the way it was on began.
        let now: [Any?] = keys.map { key in
            seen?.value(forKeyPath: key)
                ?? (state.moving ? (layer.animation(forKey: "presence.\(key)") as? CABasicAnimation)?.fromValue : nil)
        }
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
        let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        var scaled = CATransform3DMakeTranslation(dx, dy, 0)
        scaled = CATransform3DScale(scaled, small, small, 1)
        scaled = CATransform3DTranslate(scaled, -dx, -dy, 0)
        let away = NSValue(caTransform3D: scaled), here = NSValue(caTransform3D: CATransform3DIdentity)
        let ink = glass == nil ? view.alphaValue : 1
        var moves: [(String, Any, Any)] = [
            (keys[0], shown ? away : here, shown ? here : away),
            (keys[1], shown ? 0 : ink, shown ? ink : 0),
        ]
        // A filter over system glass breaks its backdrop: glass goes sharp.
        if glass != nil || !holdsGlass(view) {
            let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0])
            filter?.name = "presence"
            layer.filters = filter.map { [$0] }
            moves.append((keys[2], shown ? soft : 0, shown ? 0 : soft))
        }
        // Going is quicker than coming: ~200 and ~300 ms.
        let law = shown ? Motion.slow.eased : Motion.fast.eased
        for (index, (key, from, to)) in moves.enumerated() {
            let animation = CASpringAnimation(keyPath: key)
            animation.mass = law.mass
            animation.stiffness = law.stiffness
            animation.damping = law.damping
            animation.fromValue = now[index] ?? from
            animation.toValue = to
            // Ended as soon as it looks landed (a hundredth and a half short),
            // not when the spring is mathematically still: the glass waits on it.
            animation.duration = shown ? min(law.landing, Motion.Time.presenceIn) : law.landing
            // Held at the end until `rest` takes over: no frame of the old look.
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "presence.\(key)")
        }
        CATransaction.commit()
    }

    /// The end of it: shown as it is, or hidden.
    private static func rest(_ view: NSView, _ state: State) {
        state.moving = false
        view.isHidden = !state.shown
        let glass = view as? GlassButton
        guard let layer = glass?.presencePlane ?? view.layer else { return }
        defer { glass?.dropPresencePlane() }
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

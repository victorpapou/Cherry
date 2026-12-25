import AppKit
import QuartzCore

/// The one way a thing comes and goes — Radian's own mechanism, one to one
/// (owner 2026-12-24, its `ShellGlassGroup` apply, `0x10065f95c`). The view's
/// live layer is animated: scale 0.9 about the middle, opacity and a gaussian
/// blur of 7. What the view holds keeps drawing the whole time — the glass is
/// never swapped for a stand-in, the filter goes straight onto the layer
/// Radian puts its glass under. The end values are laid into the layer at
/// once, inside a transaction with actions off, and three springs play over
/// them (`presence.transform`, `presence.opacity`,
/// `presence.filters.gaussianBlur.inputRadius`): Radian's
/// `Spring(duration: 0.25, bounce: 0)` as a
/// `CASpringAnimation(perceptualDuration:bounce:)` with
/// `duration = settlingDuration`, no fill mode — at the end the animation
/// removes itself and the model holds. Asked again mid-flight, it starts from
/// what is seen (`presentation()`), as Radian does while `presence.opacity`
/// still runs. Gone, the view is `isHidden`: no clicks, nothing for
/// VoiceOver. The layer's own opacity follows the view's `alphaValue`
/// (hover, disabled) at rest.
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
    /// Radian's constants: scale 0.9↔1, blur 7↔0, opacity 0↔1.
    private static let small: CGFloat = 0.9
    private static let soft: CGFloat = 7
    /// Radian's spring: `SwiftUI.Spring(duration: 0.25, bounce: 0)`.
    private static let perceptualDuration: CFTimeInterval = 0.25
    private static let bounce: CGFloat = 0
    private static let prefix = "presence."

    /// The system's ask, swappable so tests can stand in for it.
    static var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `done` comes once it has settled so, and not at all if turned round first.
    static func set(_ view: NSView, shown: Bool, animated: Bool = true, done: (() -> Void)? = nil) {
        let state = table.object(forKey: view) ?? State(shown: !view.isHidden)
        table.setObject(state, forKey: view)
        let still = reducesMotion()
        // A bar item just unhidden has its view in no window until the next
        // turn of the loop: coming then, not at once. The view may take more
        // than one turn to return — the owner's archive button lost its whole
        // flight to a single ask (2026-12-24) — so it waits, asking each turn
        // while the view is still homeless.
        if animated, shown, !still, view.window == nil, view.superview != nil, view.isHidden || !state.shown {
            state.shown = true
            state.turn += 1
            state.moving = false
            view.isHidden = true
            let turn = state.turn
            awaitWindow(view, state, turn: turn, done: done)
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
        let calm = !animated || view.window == nil || still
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
        guard let layer = view.layer else {
            rest(view, state)
            done?()
            return
        }
        state.moving = true
        let turn = state.turn
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak view] in
            MainActor.assumeIsolated {
                guard let view, state.turn == turn else { return }
                rest(view, state)
                done?()
            }
        }
        // The blur filter carries the end radius at once (Radian's blur
        // helper); the spring plays over it.
        blur(layer, to: shown ? 0 : soft)
        // Radian sets the model values, then reads what is seen: mid-flight
        // the spring starts from the presentation, fresh from the ends it was
        // resting at. The view's own ink (hover, disabled) is kept at rest.
        let ink = Double(view.alphaValue)
        layer.opacity = Float(shown ? ink : 0)
        layer.transform = scaled(layer, shown ? 1 : small)
        let running = layer.animation(forKey: prefix + "opacity") != nil
        let seen = running ? (layer.presentation() ?? layer) : nil
        func from(_ key: String, _ fallback: Any) -> Any {
            seen?.value(forKeyPath: key) ?? fallback
        }
        play(layer, "transform",
             from: from("transform", NSValue(caTransform3D: scaled(layer, shown ? small : 1))),
             to: NSValue(caTransform3D: scaled(layer, shown ? 1 : small)))
        play(layer, "opacity",
             from: from("opacity", NSNumber(value: shown ? 0 : ink)),
             to: NSNumber(value: shown ? ink : 0))
        play(layer, "filters.gaussianBlur.inputRadius",
             from: from("filters.gaussianBlur.inputRadius", NSNumber(value: shown ? soft : 0)),
             to: NSNumber(value: shown ? 0 : soft))
        CATransaction.commit()
    }

    /// Turns of the loop to wait for a homeless view before coming plainly.
    private static let hops: Int = 60

    /// Asks each turn until the view is back in a window, then comes as it
    /// should. A turn of the owner's away, it falls back to the instant path.
    private static func awaitWindow(_ view: NSView, _ state: State, turn: Int, left: Int = hops, done: (() -> Void)?) {
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated {
                guard let view, state.turn == turn else { return }
                if view.window != nil {
                    set(view, shown: true, animated: true, done: done)
                } else if left > 0 {
                    awaitWindow(view, state, turn: turn, left: left - 1, done: done)
                } else {
                    set(view, shown: true, animated: false, done: done)
                }
            }
        }
    }

    /// One of the three springs, exactly as Radian builds it: perceptual
    /// duration and bounce, `duration = settlingDuration`, from, to — nothing
    /// else. At the end it removes itself and the model holds.
    private static func play(_ layer: CALayer, _ key: String, from: Any, to: Any) {
        let animation = CASpringAnimation(perceptualDuration: perceptualDuration, bounce: bounce)
        animation.keyPath = key
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: prefix + key)
    }

    /// Radian's blur helper (`0x1006501e0`): the filter named `gaussianBlur`
    /// carries the end radius at once — present, it is set through the layer;
    /// absent, it is made and hung on.
    private static func blur(_ layer: CALayer, to radius: CGFloat) {
        let make = NSSelectorFromString("filterWithType:")
        guard let kind = NSClassFromString("CAFilter") as? NSObject.Type, kind.responds(to: make)
        else { return }
        let present = (layer.filters ?? []).contains {
            ($0 as? NSObject)?.value(forKey: "name") as? String == "gaussianBlur"
        }
        if present {
            layer.setValue(radius, forKeyPath: "filters.gaussianBlur.inputRadius")
            return
        }
        guard let filter = kind.perform(make, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject
        else { return }
        filter.setValue("gaussianBlur", forKey: "name")
        filter.setValue(radius, forKey: "inputRadius")
        layer.filters = (layer.filters ?? []) + [filter]
    }

    /// A scale about the middle of the layer, whatever its anchor: Radian
    /// builds the same translate-scale-translate around the bounds' midpoint.
    private static func scaled(_ layer: CALayer, _ scale: CGFloat) -> CATransform3D {
        let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        var t = CATransform3DMakeTranslation(dx, dy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        return CATransform3DTranslate(t, -dx, -dy, 0)
    }

    /// The end of it: shown as it is, or hidden; the layer keeps nothing of
    /// the motion — Radian's instant path, model values laid in, the filter
    /// and the animations gone.
    private static func rest(_ view: NSView, _ state: State) {
        state.moving = false
        view.isHidden = !state.shown
        guard let layer = view.layer else { return }
        for key in layer.animationKeys() ?? [] where key.hasPrefix(prefix) {
            layer.removeAnimation(forKey: key)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = Float(state.shown ? view.alphaValue : 0)
        layer.transform = scaled(layer, state.shown ? 1 : small)
        let left = (layer.filters ?? []).filter {
            ($0 as? NSObject)?.value(forKey: "name") as? String != "gaussianBlur"
        }
        layer.filters = left.isEmpty ? nil : left
        CATransaction.commit()
    }
}

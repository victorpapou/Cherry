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
        /// The glass is back under its fading stand-in: what is seen is whole.
        var handing = false
        init(shown: Bool) { self.shown = shown }
    }

    private static let table = NSMapTable<NSView, State>.weakToStrongObjects()
    private static let small = 0.9
    private static let soft = 7.0
    private static let arrival = 0.7
    private static let blurKey = "filters.presence.inputRadius"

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
        // Glass is blurred and faded on its two pictures, anything else on
        // its own layer.
        let blurred = glass?.presenceSoft ?? layer
        let sharp = glass?.presenceSharp
        // A filter over system glass breaks its backdrop: glass goes sharp.
        let blurs = glass != nil || !holdsGlass(view)
        let ink = glass == nil ? Double(view.alphaValue) : 1
        // From what is seen; turned round before the first frame there is
        // nothing seen yet, so from where the way it was on began.
        func now(_ target: CALayer, _ key: String) -> Double? {
            guard state.moving else { return nil }
            if let seen = target.presentation()?.value(forKeyPath: key) as? Double { return seen }
            return (target.animation(forKey: "presence.\(key)") as? CAKeyframeAnimation)?.values?.first as? Double
        }
        let whole = Look(opacity: ink, scale: 1, blur: 0, sharp: 1)
        let end = shown ? Look(opacity: 0, scale: small, blur: soft, sharp: 0) : whole
        // Turned round in the handover the glass under the plane makes it whole
        // on screen, whatever is left of the plane.
        let from = state.handing ? whole : Look(
            opacity: now(layer, "opacity") ?? end.opacity,
            scale: now(layer, "transform.scale") ?? end.scale,
            blur: now(blurred, blurKey) ?? end.blur,
            sharp: sharp.flatMap { now($0, "opacity") } ?? end.sharp
        )
        state.handing = false
        state.moving = true
        let turn = state.turn
        let full = shown ? Motion.Time.presenceIn : Motion.Time.presenceOut
        // Glass coming stops short, sharp and standing: the rest of the run is
        // the handover.
        let run = glass != nil && shown ? full * arrival : full
        let frames = Int((run * 120).rounded(.up))
        let looks = (0...frames).map { look(at: run * Double($0) / Double(frames), coming: shown, from: from, ink: ink) }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak view] in
            MainActor.assumeIsolated {
                guard let view, state.turn == turn else { return }
                if shown, let glass = view as? GlassButton, glass.presencePlane != nil {
                    handOver(glass, state, lasting: full - run, done: done)
                } else {
                    rest(view, state)
                    done?()
                }
            }
        }
        func play(_ target: CALayer, _ key: String, _ values: [Double]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = run
            // Held at the end until `rest` takes over: no frame of the old look.
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            target.add(animation, forKey: "presence.\(key)")
        }
        // About the middle, whatever the layer's anchor.
        let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        play(layer, "transform.scale", looks.map(\.scale))
        if dx != 0 { play(layer, "transform.translation.x", looks.map { Double(dx) * (1 - $0.scale) }) }
        if dy != 0 { play(layer, "transform.translation.y", looks.map { Double(dy) * (1 - $0.scale) }) }
        play(layer, "opacity", looks.map(\.opacity))
        if let sharp {
            play(sharp, "opacity", looks.map(\.sharp))
            // Under the sharp copy the soft one leaves, late enough that the
            // two together never thin out.
            play(blurred, "opacity", looks.map { 1 - $0.sharp * $0.sharp })
        }
        if blurs {
            let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0])
            filter?.name = "presence"
            blurred.filters = filter.map { [$0] }
            play(blurred, blurKey, looks.map(\.blur))
            // A button without glass is sharp well before the end: its filter
            // goes then, not at the last frame.
            if shown, glass == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + run * arrival + 0.02) { [weak blurred] in
                    MainActor.assumeIsolated {
                        guard state.turn == turn, state.moving else { return }
                        blurred?.filters = nil
                    }
                }
            }
        }
        CATransaction.commit()
    }

    /// The glass is put back under the plane, which is whole and covers it,
    /// and the plane fades off. Chained to the flight's own end, so the two
    /// cannot drift apart.
    private static func handOver(_ view: GlassButton, _ state: State, lasting: Double, done: (() -> Void)?) {
        guard let plane = view.presencePlane else { return }
        state.handing = true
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
        view.presenceSoft?.filters = nil
        view.revealUnderPresencePlane()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0]
        fade.duration = lasting
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        plane.add(fade, forKey: "presence.opacity")
        CATransaction.commit()
    }

    /// One frame of a coming or a going: the whole's opacity and size, the
    /// blur, and how much of the sharp picture lies over the blurred one.
    struct Look: Equatable {
        var opacity, scale, blur, sharp: Double
    }

    /// Coming, everything arrives at `arrival` of the run and the button
    /// stands sharp for what is left. Going, it starts
    /// gently and then falls away. Either way from `from`, ending exactly.
    static func look(at t: Double, coming: Bool, from: Look, ink: Double) -> Look {
        let run = coming ? Motion.Time.presenceIn : Motion.Time.presenceOut
        let law = coming ? Motion.slow.eased : Motion.normal.eased
        func mix(_ a: Double, _ b: Double, _ part: Double) -> Double { a + (b - a) * part }
        func ease(_ a: Double, _ b: Double) -> Double {
            let x = min(max((t - a) / (b - a), 0), 1)
            return x * x * (3 - 2 * x)
        }
        let part = law.part(t, of: run)
        guard coming else {
            return Look(
                opacity: mix(from.opacity, 0, pow(part, 1.5)), scale: mix(from.scale, small, part),
                blur: mix(from.blur, soft, part * part), sharp: mix(from.sharp, 0, ease(0, run * 0.2))
            )
        }
        let early = law.part(t / arrival, of: run)
        return Look(
            opacity: mix(from.opacity, ink, early), scale: mix(from.scale, 1, early),
            blur: mix(from.blur, 0, early), sharp: mix(from.sharp, 1, ease(run * 0.4, run * arrival))
        )
    }

    /// The end of it: shown as it is, or hidden.
    private static func rest(_ view: NSView, _ state: State) {
        state.moving = false
        state.handing = false
        view.isHidden = !state.shown
        let glass = view as? GlassButton
        guard let layer = glass?.presencePlane ?? view.layer else { return }
        defer { glass?.dropPresencePlane() }
        for key in layer.animationKeys() ?? [] where key.hasPrefix("presence.") {
            layer.removeAnimation(forKey: key)
        }
        if layer.filters?.contains(where: { ($0 as? CIFilter)?.name == "presence" }) == true {
            layer.filters = nil
        }
    }

    private static func holdsGlass(_ view: NSView) -> Bool {
        if #available(macOS 26.0, *), view is NSGlassEffectView { return true }
        return view is NSVisualEffectView || view.subviews.contains(where: holdsGlass)
    }
}

import AppKit
import QuartzCore

/// One sign shrinks away into a blur as the next grows in out of it
/// (docs/INTERACTIONS.md): two layers on springs of scale, opacity and
/// blur, after Radian's reload button. No turn (owner 2026-12-20). Not the system's symbol
/// replace — it shifts signs of different shapes (owner 2026-12-20). The
/// view's own frame and image position are never touched.
@MainActor
enum IconSwap {
    private static let small: CGFloat = 0.4
    private static let soft: CGFloat = 3

    static func swap(_ view: NSImageView, to image: NSImage) {
        view.wantsLayer = true
        guard view.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let host = view.superview else {
            view.image = image
            return
        }
        // The old sign leaves on a stand-in laid over the view.
        let old = NSImageView(frame: view.frame)
        old.image = view.image
        old.imageScaling = view.imageScaling
        old.imageAlignment = view.imageAlignment
        old.contentTintColor = view.contentTintColor
        old.wantsLayer = true
        host.addSubview(old, positioned: .above, relativeTo: view)
        view.image = image
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { old.removeFromSuperview() } }
        run(old, leaving: true)
        run(view, leaving: false)
        CATransaction.commit()
    }

    /// The same way in, or out, for a sign that stands alone. Turned round
    /// midway it goes on from where it is. `done` comes at the end, or at once
    /// when there is nothing to show it on; a sign that left stays unseen
    /// until `settle`.
    static func pop(_ view: NSView, _ on: Bool, done: @escaping () -> Void) {
        view.wantsLayer = true
        guard view.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return done() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated(done) }
        run(view, leaving: !on, onward: view.layer?.animation(forKey: "swap.transform") != nil)
        CATransaction.commit()
    }

    /// The sign as it is without any of it.
    static func settle(_ view: NSView) {
        for key in ["transform", "opacity", "filters.blur.inputRadius"] {
            view.layer?.removeAnimation(forKey: "swap.\(key)")
        }
        view.layer?.filters = nil
    }

    private static func run(_ view: NSView, leaving: Bool, onward: Bool = false) {
        view.layerUsesCoreImageFilters = true
        guard let layer = view.layer else { return }
        let seen = onward ? layer.presentation() : nil
        // About the middle, whatever the layer's anchor.
        let dx = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * view.bounds.height
        func scaled(_ scale: CGFloat) -> NSValue {
            var t = CATransform3DMakeTranslation(dx, dy, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            return NSValue(caTransform3D: CATransform3DTranslate(t, -dx, -dy, 0))
        }
        let now = ["transform", "opacity", "filters.blur.inputRadius"].map { seen?.value(forKeyPath: $0) }
        let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0])
        filter?.name = "blur"
        layer.filters = filter.map { [$0] }
        let moves: [(String, Any, Any)] = [
            ("transform", scaled(leaving ? 1 : small), scaled(leaving ? small : 1)),
            ("opacity", leaving ? 1 : 0, leaving ? 0 : 1),
            ("filters.blur.inputRadius", leaving ? 0 : soft, leaving ? soft : 0),
        ]
        let law = Motion.normal.eased
        for ((key, from, to), now) in zip(moves, now) {
            let animation = CASpringAnimation(keyPath: key)
            animation.mass = law.mass
            animation.stiffness = law.stiffness
            animation.damping = law.damping
            animation.fromValue = now ?? from
            animation.toValue = to
            animation.duration = animation.settlingDuration
            if leaving {
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
            }
            layer.add(animation, forKey: "swap.\(key)")
        }
    }
}

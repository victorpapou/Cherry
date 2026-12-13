import AppKit
import QuartzCore

/// The motion of the timer island's buttons, on v1's header presets
/// (`tuning.rs`): a button comes and goes by scale, blur and alpha
/// (`HEADER_BUTTON`, a touch of give), and one that stays slides to its new
/// place (`HEADER_SWAP`, critical).
@MainActor
enum PillMotion {
    static let button = Spring(mass: 1, stiffness: 420, damping: 35)
    static let swap = Spring(mass: 1, stiffness: 718, damping: 53.7)

    private static func spring(_ key: String, _ law: Spring, from: Any, to: Any) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: key)
        animation.mass = law.mass
        animation.stiffness = law.stiffness
        animation.damping = law.damping
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        return animation
    }

    private static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The view jumped by `-dx`; it is seen to travel there.
    static func slide(_ view: NSView, from dx: CGFloat) {
        guard !calm, abs(dx) > 0.5 else { return }
        let animation = spring("transform.translation.x", swap, from: dx, to: 0)
        animation.isAdditive = true
        view.layer?.add(animation, forKey: nil)
    }

    /// Comes in small and soft (`out`: goes that way, and stays so).
    static func pop(_ view: NSView, out: Bool) {
        view.wantsLayer = true
        guard !calm, let layer = view.layer else { return }
        // About the middle, whatever the layer's anchor.
        let dx = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * view.bounds.height
        var small = CATransform3DMakeTranslation(dx, dy, 0)
        small = CATransform3DScale(small, 0.8, 0.8, 1)
        small = CATransform3DTranslate(small, -dx, -dy, 0)
        let identity = CATransform3DIdentity
        let scale = spring(
            "transform", button,
            from: NSValue(caTransform3D: out ? identity : small), to: NSValue(caTransform3D: out ? small : identity)
        )
        view.layerUsesCoreImageFilters = true
        let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 0])
        filter?.name = "blur"
        layer.filters = filter.map { [$0] }
        let blur = spring("filters.blur.inputRadius", swap, from: out ? 0 : 5, to: out ? 5 : 0)
        if out {
            for animation in [scale, blur] {
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
            }
        }
        layer.add(scale, forKey: "pop")
        layer.add(blur, forKey: "soft")
    }

    /// Takes off what `pop(out:)` left on a view that stays after all.
    static func settle(_ view: NSView) {
        view.layer?.removeAnimation(forKey: "pop")
        view.layer?.removeAnimation(forKey: "soft")
        view.layer?.filters = nil
    }
}

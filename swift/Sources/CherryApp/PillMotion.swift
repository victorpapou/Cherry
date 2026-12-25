import AppKit
import QuartzCore

/// The motion of the timer island: a button that stays slides to its new place
/// without bounce. Coming and going is `Presence`'s.
@MainActor
enum PillMotion {
    static let swap = Motion.normal.eased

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
}

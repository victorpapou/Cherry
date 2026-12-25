import SwiftUI

/// The old sign shrinks away into a blur while the new one grows in out of it,
/// as Radian's reload button does (owner 2026-12-20, docs/INTERACTIONS.md).
/// No bounce — one of our own made it jerk (owner 2026-12-13). Every sign
/// that changes under the eyes goes through it.
struct SwapIcon: View {
    let symbol: String
    @State private var shown: String?
    @State private var old: String?
    @State private var swaps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swapped = Date.distantPast
    /// A swap is let finish: changes on top of it wait for the last of them.
    private static let settle: TimeInterval = 0.28

    var body: some View {
        // Keyframes, not a transition: a transition left the sign unseen
        // after a start and a stop (owner 2026-12-20). At rest the new sign
        // is whole and the old one gone, whatever became of the animation.
        ZStack {
            sign(old ?? symbol, rest: 0, from: 1)
            sign(shown ?? symbol, rest: 1, from: 0)
        }
            // Flattened first: fading under a button's blend made it blink.
            .compositingGroup()
            .task(id: symbol) {
                guard let now = shown else { return shown = symbol }
                guard now != symbol else { return }
                let wait = Self.settle - Date().timeIntervalSince(swapped)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                old = now
                shown = symbol
                swaps += 1
                swapped = Date()
            }
    }

    /// `whole`: 1 is the sign itself, 0 is small, soft and gone.
    private func sign(_ name: String, rest: Double, from: Double) -> some View {
        Image(systemName: name)
            .keyframeAnimator(initialValue: rest, trigger: swaps) { [reduceMotion] view, whole in
                view
                    .scaleEffect(reduceMotion ? 1 : 0.4 + 0.6 * whole)
                    .blur(radius: reduceMotion ? 0 : 3 * (1 - whole))
                    .opacity(whole)
            } keyframes: { _ in
                MoveKeyframe(from)
                CubicKeyframe(rest, duration: Motion.Time.normal)
            }
    }
}

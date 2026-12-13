import SwiftUI

/// The system's swap, layer by layer: the old sign shrinks away, the new one
/// grows in. Nothing on top of it — a bounce of our own made it jerk
/// (owner 2026-12-13).
struct SwapIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .contentTransition(.symbolEffect(.replace.byLayer.downUp))
            .animation(.smooth(duration: 0.35), value: symbol)
            // Flattened first: fading under a button's blend made it blink.
            .compositingGroup()
    }
}

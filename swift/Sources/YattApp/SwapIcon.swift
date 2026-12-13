import SwiftUI

/// The system's own swap, layer by layer, with a layered bounce on top: what
/// stands between «replace» and «bounce» (owner 2026-12-13).
struct SwapIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .contentTransition(.symbolEffect(.replace.byLayer))
            .symbolEffect(.bounce.byLayer, value: symbol)
            .animation(.default, value: symbol)
            // Flattened first: fading under a button's blend made it blink.
            .compositingGroup()
    }
}

import SwiftUI

/// The system's swap, layer by layer: the old sign shrinks away, the new one
/// grows in. Nothing on top of it — a bounce of our own made it jerk
/// (owner 2026-12-13). Every sign that changes under the eyes goes through it.
struct SwapIcon: View {
    let symbol: String
    @State private var shown: String?
    @State private var swapped = Date.distantPast
    /// A swap is let finish: changes on top of it wait for the last of them.
    private static let settle: TimeInterval = 0.28

    var body: some View {
        Image(systemName: shown ?? symbol)
            .contentTransition(.symbolEffect(.replace.byLayer.downUp, options: .speed(1.5)))
            .animation(.smooth(duration: Motion.Time.normal), value: shown)
            // Flattened first: fading under a button's blend made it blink.
            .compositingGroup()
            .task(id: symbol) {
                guard let now = shown else { return shown = symbol }
                guard now != symbol else { return }
                let wait = Self.settle - Date().timeIntervalSince(swapped)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                shown = symbol
                swapped = Date()
            }
    }
}

import AppKit
import SwiftUI

/// The system's swap, layer by layer: the old sign shrinks away, the new one
/// grows in. Nothing on top of it — a bounce of our own made it jerk
/// (owner 2026-12-13).
struct SwapIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .contentTransition(.symbolEffect(.replace.byLayer.downUp, options: .speed(1.5)))
            .animation(.smooth(duration: 0.23), value: symbol)
            // Flattened first: fading under a button's blend made it blink.
            .compositingGroup()
    }
}

/// The same swap for AppKit's pictures: every sign that changes under the
/// eyes goes through this or `SwapIcon`.
extension NSImageView {
    func swapSymbol(_ next: NSImage) {
        guard image != nil, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return image = next
        }
        setSymbolImage(next, contentTransition: .replace.byLayer.downUp, options: .speed(1.5))
    }
}

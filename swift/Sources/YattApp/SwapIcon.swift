import SwiftUI

/// Between the system's «replace» and «bounce» (owner 2026-12-13): the old
/// sign shrinks away blurred, the new one springs past its size and settles.
struct SwapIcon: View {
    let symbol: String

    private struct Away: ViewModifier {
        let away: Bool

        func body(content: Content) -> some View {
            content.scaleEffect(away ? 0.4 : 1).blur(radius: away ? 3 : 0).opacity(away ? 0 : 1)
        }
    }

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .id(symbol)
                .transition(.asymmetric(
                    insertion: .modifier(active: Away(away: true), identity: Away(away: false))
                        .animation(.spring(duration: 0.28, bounce: 0.5)),
                    removal: .modifier(active: Away(away: true), identity: Away(away: false))
                        .animation(.easeOut(duration: 0.1))
                ))
        }
        .animation(.spring(duration: 0.28, bounce: 0.5), value: symbol)
        // Flattened first: fading and blurring under a button's blend made
        // the sign blink.
        .compositingGroup()
    }
}

import SwiftUI

/// What a button of the timer island shows: a symbol, words or both. The
/// system's own transitions carry one into the next (owner 2026-12-13): the
/// symbol is replaced, digits roll, new words are written in letter by letter
/// (`TextTransition`, from the owner's CustVPN).
@MainActor
@Observable
final class PillModel {
    var symbol: String?
    var title = ""
    /// Words of one kind roll their digits; a new kind is written in anew.
    var kind = ""
    var size: CGFloat = 12
    var tint = NSColor.labelColor
    var angle: Double = 0
    var dim = false
    var logo = false
}

struct PillFace: View {
    let model: PillModel

    var body: some View {
        HStack(spacing: 3) {
            if model.logo {
                Image(nsImage: CherryLogo.image)
                    .resizable()
                    .frame(width: model.size, height: model.size)
                    .opacity(model.dim ? 0.5 : 1)
            }
            if let symbol = model.symbol {
                SwapIcon(symbol: symbol)
                    .font(.system(size: model.size, weight: .semibold))
                    .foregroundStyle(Color(nsColor: model.tint))
                    .rotationEffect(.degrees(model.angle))
            }
            if !model.title.isEmpty {
                Text(model.title)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: model.dim ? .secondaryLabelColor : .labelColor))
                    .contentTransition(.numericText())
                    .fixedSize()
                    .id(model.kind)
                    .transition(AsymmetricTransition(
                        insertion: TextTransition(),
                        removal: OpacityTransition().animation(.easeOut(duration: Motion.Time.faster))
                    ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Animation {
    /// A `Motion` spring for what SwiftUI draws.
    static func spring(_ law: Spring) -> Animation {
        .interpolatingSpring(stiffness: law.stiffness, damping: law.damping)
    }
}

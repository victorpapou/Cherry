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
}

struct PillFace: View {
    let model: PillModel

    var body: some View {
        HStack(spacing: 3) {
            if model.symbol == "chevron.down" {
                SmoothChevron()
                    .stroke(Color(nsColor: model.tint), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .frame(width: 9, height: 4)
                    .rotationEffect(.degrees(model.angle))
            } else if let symbol = model.symbol {
                Image(systemName: symbol)
                    .font(.system(size: model.size, weight: .semibold))
                    .foregroundStyle(Color(nsColor: model.tint))
                    .contentTransition(.symbolEffect(.replace.downUp))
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

private struct SmoothChevron: Shape {
    func path(in rect: CGRect) -> Path {
        Path(NSBezierPath.chevron(
            center: NSPoint(x: rect.midX, y: rect.midY), width: rect.width, height: rect.height
        ).cgPath)
    }
}

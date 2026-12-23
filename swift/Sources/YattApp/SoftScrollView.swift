import AppKit
import QuartzCore
import SwiftUI
import YattUI

/// The foot of everything that scrolls up and down, one for the whole app
/// (owner 2026-12-23: «во всех скролл-контейнерах такая маска должна быть
/// одинаковая»): what lies there pales and is never gone. It is there while
/// something is left below, and goes with the last points of the scroll.
enum FootMelt {
    /// What is left of the ink at the very foot.
    static let ink: CGFloat = 0.2
    /// Palest up to here from the foot, whole from `height` on.
    static let low = Layout.columnFooterHeight * 0.25
    static let height = Layout.columnFooterHeight + 16

    /// The ink at the foot with `left` points still to scroll.
    static func ink(left: CGFloat) -> CGFloat {
        1 - (1 - ink) * min(1, max(0, left / height))
    }

    /// The mask's last stops, counted from the head of a view `room` high.
    static func stops(room: CGFloat, left: CGFloat) -> [(color: CGColor, place: CGFloat)] {
        guard room > height else { return [(NSColor.black.cgColor, 1)] }
        let least = ink(left: left)
        return ramp(to: least).map { step in
            (NSColor.black.withAlphaComponent(step.ink).cgColor, 1 - (height - (height - low) * step.at) / room)
        } + [(NSColor.black.withAlphaComponent(least).cgColor, 1)]
    }

    /// From the whole ink down to `least`, eased at both ends as the head's
    /// melt is: no line where it begins or ends (owner 2026-12-23).
    static func ramp(to least: CGFloat) -> [(at: CGFloat, ink: CGFloat)] {
        (0...8).map { CGFloat($0) / 8 }.map { ($0, 1 - (1 - least) * $0 * $0 * (3 - 2 * $0)) }
    }
}

extension View {
    /// `FootMelt` for SwiftUI's own scroll views.
    func footMelt() -> some View { modifier(FootMeltModifier()) }
}

private struct FootMeltModifier: ViewModifier {
    @State private var ink: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.containerSize.height > FootMelt.height
                    ? FootMelt.ink(left: $0.contentSize.height + $0.contentInsets.bottom - $0.visibleRect.maxY) : 1
            } action: { _, now in ink = now }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        stops: FootMelt.ramp(to: ink).map { .init(color: .black.opacity($0.ink), location: $0.at) },
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: FootMelt.height - FootMelt.low)
                    Color.black.opacity(ink).frame(height: FootMelt.low)
                }
            }
    }
}

/// A scroll view whose content melts away at its ends, the soft scroll edge:
/// what lies on top (a button, the titlebar's buttons) stays readable.
class SoftScrollView: NSScrollView {
    var fadeTop: CGFloat = 0 { didSet { needsLayout = true } }
    /// A solid strip before the top melt begins: the smear keeps its size
    /// but starts further from the edge (owner 2026-12-17).
    var fadeTopOffset: CGFloat = 0 { didSet { needsLayout = true } }

    /// Under a head of this height the content only shows through: on glass
    /// the head can lay no colour of its own.
    var veiledTop: CGFloat = 0 { didSet { needsLayout = true } }
    /// What is left of it there.
    static let veiled: CGFloat = 0.2

    /// The head melts only as far as something lies beyond it: at rest the
    /// first lines are untouched, as on a task's page.
    var growsTop = false { didSet { needsLayout = true } }
    /// The knob's own stops, where the view has round corners to clear.
    var knobStop: CGFloat? { didSet { tile() } }
    /// Its upper stop, where a head lies over the content.
    var knobHead: CGFloat? { didSet { tile() } }

    /// How far down it is scrolled, at every move.
    var onScroll: ((CGFloat) -> Void)? { didSet { onScroll?(scrolledDown) } }

    private let fade = CAGradientLayer()

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        melt()
        onScroll?(scrolledDown)
    }

    override func tile() {
        super.tile()
        if let knobStop { stopKnob(at: knobStop, top: knobHead) }
    }

    override func layout() {
        super.layout()
        melt()
    }

    private func melt() {
        // Only the content fades, so that the scroller stays whole. The mask
        // lives in the clip view's own coordinates, which move as it scrolls.
        contentView.wantsLayer = true
        guard let layer = contentView.layer, bounds.height > fadeTop + FootMelt.height else {
            contentView.layer?.mask = nil
            return
        }
        // Nothing to melt: no mask either, so glass in the list stays whole.
        guard fadeTop > 0 || veiledTop > 0 || scrollLeft > 0 else { return layer.mask = nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        // Stops run from the top of the view, whichever way the layer counts.
        let down = layer.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
        let above = growsTop ? min(fadeTop, max(0, contentView.bounds.minY + contentInsets.top)) : fadeTop
        let hidden = fadeTopOffset / bounds.height
        let top = (fadeTopOffset + above) / bounds.height
        // The top melt: hidden to the offset, then the ramp of fadeTop.
        // Eased all the way: no line where a melt begins or ends.
        let steps = (0...8).map { CGFloat($0) / 8 }
        func ink(_ at: CGFloat) -> CGColor { NSColor.black.withAlphaComponent(at * at * (3 - 2 * at)).cgColor }
        let head: [(color: CGColor, place: CGFloat)]
        if veiledTop > 0 {
            let pale = NSColor.black.withAlphaComponent(Self.veiled).cgColor
            let line = veiledTop / bounds.height
            head = [(pale, 0), (pale, line), (ink(1), line)]
        } else {
            head = [(ink(top > hidden ? 0 : 1), 0)]
                + steps.map { (ink(top > hidden ? $0 : 1), hidden + (top - hidden) * $0) }
        }
        let stops = head + FootMelt.stops(room: bounds.height, left: scrollLeft)
        fade.colors = stops.map(\.color)
        fade.locations = stops.map { NSNumber(value: Double($0.place)) }
        layer.mask = fade
        CATransaction.commit()
    }
}

extension NSScrollView {
    /// How much is still to be scrolled up, the foot's own room included.
    var scrollLeft: CGFloat {
        max(0, (documentView?.frame.maxY ?? 0) + contentInsets.bottom - contentView.bounds.maxY)
    }

    /// The knob stops this far from both ends, less the 3 pt it keeps inside
    /// the scroller's own frame.
    func stopKnob(at stop: CGFloat, top: CGFloat? = nil) {
        guard let bar = verticalScroller else { return }
        let end = stop - 3, head = (top ?? stop) - 3
        var frame = bar.frame
        frame.origin.y = head
        frame.size.height = max(0, bounds.height - head - end)
        bar.frame = frame
    }
}

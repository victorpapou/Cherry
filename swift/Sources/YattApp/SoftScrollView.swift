import AppKit
import QuartzCore

/// A scroll view whose content melts away at its ends, the soft scroll edge:
/// what lies on top (a button, the titlebar's buttons) stays readable.
final class SoftScrollView: NSScrollView {
    var fadeTop: CGFloat = 0 { didSet { needsLayout = true } }
    var fadeBottom: CGFloat = 0 { didSet { needsLayout = true } }
    /// A solid strip before the top melt begins: the smear keeps its size
    /// but starts further from the edge (owner 2026-12-17).
    var fadeTopOffset: CGFloat = 0 { didSet { needsLayout = true } }

    /// Where the foot's melt is wholly clear, as a share of `fadeBottom`.
    var clearBottom: CGFloat = 0.6 { didSet { needsLayout = true } }
    /// An end melts only as far as something lies beyond it: at rest the
    /// first and the last lines are untouched, as on a task's page.
    var growsTop = false { didSet { needsLayout = true } }
    var growsBottom = false { didSet { needsLayout = true } }
    /// The knob's own stops, where the view has round corners to clear.
    var knobStop: CGFloat? { didSet { tile() } }

    private let fade = CAGradientLayer()

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        melt()
    }

    override func tile() {
        super.tile()
        if let knobStop { stopKnob(at: knobStop) }
    }

    override func layout() {
        super.layout()
        melt()
    }

    private func melt() {
        // Only the content fades, so that the scroller stays whole. The mask
        // lives in the clip view's own coordinates, which move as it scrolls.
        contentView.wantsLayer = true
        guard let layer = contentView.layer, bounds.height > fadeTop + fadeBottom else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        // Stops run from the top of the view, whichever way the layer counts.
        let down = layer.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
        let seen = contentView.bounds
        let above = growsTop ? min(fadeTop, max(0, seen.minY + contentInsets.top)) : fadeTop
        let end = (documentView?.frame.maxY ?? 0) + contentInsets.bottom
        let below = growsBottom ? min(fadeBottom, max(0, end - seen.maxY)) : fadeBottom
        let hidden = fadeTopOffset / bounds.height
        let top = (fadeTopOffset + above) / bounds.height
        let bottom = below / bounds.height
        // Gone before the foot's button, so nothing shows through around it.
        // The top melt: hidden to the offset, then the ramp of fadeTop.
        // Eased all the way: no line where a melt begins or ends.
        let steps = (0...8).map { CGFloat($0) / 8 }
        func ink(_ at: CGFloat) -> CGColor { NSColor.black.withAlphaComponent(at * at * (3 - 2 * at)).cgColor }
        // An end with nothing beyond it is whole to its very edge.
        let foot = 1 - bottom * clearBottom
        fade.colors = [ink(top > hidden ? 0 : 1)] + steps.map { ink(top > hidden ? $0 : 1) }
            + steps.reversed().map { ink(bottom > 0 ? $0 : 1) } + [ink(bottom > 0 ? 0 : 1)]
        let places = [0] + steps.map { hidden + (top - hidden) * $0 }
            + steps.map { 1 - bottom + (foot - 1 + bottom) * $0 } + [1]
        fade.locations = places.map { NSNumber(value: Double($0)) }
        layer.mask = fade
        CATransaction.commit()
    }
}

extension NSScrollView {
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

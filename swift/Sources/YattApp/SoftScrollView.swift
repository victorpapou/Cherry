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

    private let fade = CAGradientLayer()

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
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
        let hidden = fadeTopOffset / bounds.height
        let top = (fadeTopOffset + fadeTop) / bounds.height
        let bottom = fadeBottom / bounds.height
        let clear = NSColor.black.withAlphaComponent(0).cgColor
        let full = NSColor.black.cgColor
        // Gone before the foot's button, so nothing shows through around it.
        // The top melt: hidden to the offset, then the ramp of fadeTop.
        fade.colors = [clear, clear, full, full, clear, clear]
        fade.locations = [0, hidden, top, 1 - bottom, 1 - bottom * 0.6, 1].map { NSNumber(value: Double($0)) }
        layer.mask = fade
        CATransaction.commit()
    }
}

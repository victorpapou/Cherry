import AppKit
import QuartzCore

/// A scroll view whose content melts away at its ends, the soft scroll edge:
/// what lies on top (a button, the titlebar's buttons) stays readable.
final class SoftScrollView: NSScrollView {
    var fadeTop: CGFloat = 0 { didSet { needsLayout = true } }
    var fadeBottom: CGFloat = 0 { didSet { needsLayout = true } }

    private let fade = CAGradientLayer()

    override func layout() {
        super.layout()
        wantsLayer = true
        guard let layer, bounds.height > fadeTop + fadeBottom else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        // Stops run from the top of the view, whichever way the layer counts.
        let down = layer.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
        let top = fadeTop / bounds.height, bottom = fadeBottom / bounds.height
        let clear = NSColor.black.withAlphaComponent(0).cgColor
        let thin = NSColor.black.withAlphaComponent(0.15).cgColor
        let full = NSColor.black.cgColor
        fade.colors = [clear, full, full, thin, clear]
        fade.locations = [0, top, 1 - bottom, 1 - bottom * 0.45, 1].map { NSNumber(value: Double($0)) }
        layer.mask = fade
        CATransaction.commit()
    }
}

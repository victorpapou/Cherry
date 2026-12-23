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

    /// How far from each end the content blurs, more and more towards the
    /// edge, before it melts (owner 2026-12-23: the melt alone was too dense).
    /// It grows with the scroll as the melt does.
    var blurTop: CGFloat = 0 { didSet { needsLayout = true } }
    var blurBottom: CGFloat = 0 { didSet { needsLayout = true } }
    static let blurRadius: CGFloat = 6

    private let fade = CAGradientLayer()
    private var blurred: BlurRamp?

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
        if blurTop + blurBottom > 0 {
            let ramp = BlurRamp(
                width: Int(bounds.width.rounded()),
                clear: Int((verticalScroller?.frame.width ?? 0).rounded(.up)),
                height: Int(bounds.height.rounded()),
                top: Int((growsTop ? min(blurTop, max(0, seen.minY + contentInsets.top)) : blurTop).rounded()),
                bottom: Int((growsBottom ? min(blurBottom, max(0, end - seen.maxY)) : blurBottom).rounded())
            )
            if ramp != blurred {
                blurred = ramp
                // On the view, not its clip: the ramp is laid from the layer's
                // zero, and a clip's own zero goes away with the scroll.
                wantsLayer = true
                self.layer?.filters = ramp.filter(radius: Self.blurRadius).map { [$0] }
            }
        }
        CATransaction.commit()
    }
}

/// The blur's strength down a view: whole at the ends, none past `top` and
/// `bottom` points from them.
private struct BlurRamp: Equatable {
    let width: Int
    /// The scroller's strip at the right stays sharp.
    let clear: Int
    let height: Int
    let top: Int
    let bottom: Int

    /// The content's own blur, so nothing is tinted and nothing lies over the
    /// cards. `CAFilter` is private: without it the ends only melt.
    func filter(radius: CGFloat) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard top + bottom > 0, width > clear, height > 0, let image,
              let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject
        else { return nil }
        filter.setValue("cherry.edge", forKey: "name")
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(image, forKey: "inputMaskImage")
        return filter
    }

    private var image: CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        for down in 0..<height {
            let above = top > 0 ? 1 - (CGFloat(down) + 0.5) / CGFloat(top) : 0
            let below = bottom > 0 ? 1 - (CGFloat(height - down) - 0.5) / CGFloat(bottom) : 0
            let at = max(0, above, below)
            context.setFillColor(CGColor(gray: 0, alpha: at * at * (3 - 2 * at)))
            // The picture's first line is its top.
            context.fill(CGRect(x: 0, y: height - 1 - down, width: width - clear, height: 1))
        }
        return context.makeImage()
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

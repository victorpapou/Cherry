import AppKit
import YattUI

/// The handle on the right edge of something whose width is set in steps: a
/// picture or a video in the note today, board columns later.
@MainActor
enum ResizeHandle {
    /// Where a pull takes hold. A very narrow thing keeps its left half.
    static func zone(_ rect: NSRect) -> NSRect {
        let height = min(rect.height, 64)
        let left = max(rect.maxX - 14, rect.midX + 2)
        return NSRect(x: left, y: rect.midY - height / 2, width: rect.maxX + 4 - left, height: height)
    }

    /// `width` on the grid: coarse steps, fine ones when narrow, never under
    /// `minimum`. Within a step of `limit` it is the full width, `full`.
    static func snap(_ width: CGFloat, minimum: CGFloat, limit: CGFloat, full: CGFloat) -> CGFloat {
        let held = max(width, minimum)
        let step = held < Layout.mediaFineBelow ? Layout.mediaFineStep : Layout.mediaStep
        let snapped = max((held / step).rounded() * step, minimum)
        return limit < snapped + step ? full : snapped
    }

    /// The bar's place on a picture's right edge.
    static func barRect(in rect: NSRect) -> NSRect {
        let height = min(48, max(16, rect.height / 3))
        return NSRect(x: rect.maxX - 10, y: rect.midY - height / 2, width: 5, height: height)
    }

    /// What the bar looks at: a patch of the picture around it, far wider
    /// than the bar, so the blur averages its neighbourhood instead of the
    /// bar's own five points.
    static let lookWidth: CGFloat = 34
    static let lookMargin: CGFloat = 12
    /// The bar's left edge inside that patch (its right edge is 10 pt from
    /// the picture's edge, the patch ends 2 pt from it).
    private static let barOffset: CGFloat = lookWidth - 8

    static func lookRect(in rect: NSRect) -> NSRect {
        let bar = barRect(in: rect)
        return NSRect(
            x: rect.maxX - 2 - lookWidth, y: bar.minY - lookMargin,
            width: lookWidth, height: bar.height + 2 * lookMargin
        )
    }

    /// The filters that give the bar its tone, in the iPhone home bar's
    /// order (owner 2026-12-23): the backdrop is first blurred hard — far
    /// wider than the bar, edges held by clamping so the edge of the patch
    /// does not darken or lighten it — then drained of colour, inverted and
    /// pushed to either a light or a dark tone. The mapping is one ramp in
    /// linear light: backdrops under `pivot` give the light tone, over it
    /// the dark one, with a narrow smooth turn between, so the tone follows
    /// a playing video without blinking, and a grey backdrop never gets a
    /// bar of its own grey (the ramp crosses the backdrop only at `pivot`).
    static func toneFilters() -> [CIFilter] {
        let light: CGFloat = 0.95, dark: CGFloat = 0.02
        let pivot: CGFloat = 0.18, steepness: CGFloat = 3
        let clamp = CIFilter(name: "CIAffineClamp")
        clamp?.setValue(NSAffineTransform(), forKey: kCIInputTransformKey)
        let blur = CIFilter(name: "CIGaussianBlur")
        blur?.setValue(24, forKey: kCIInputRadiusKey)
        // tone = light - (light - dark) * (steepness * (luma - pivot) + 0.5)
        let span = light - dark
        let weights: [CGFloat] = [0.2126, 0.7152, 0.0722]
        func row(_ k: CGFloat) -> CIVector {
            CIVector(x: -steepness * span * weights[0], y: -steepness * span * weights[1], z: -steepness * span * weights[2], w: 0)
        }
        let matrix = CIFilter(name: "CIColorMatrix")
        matrix?.setValue(row(0), forKey: "inputRVector")
        matrix?.setValue(row(0), forKey: "inputGVector")
        matrix?.setValue(row(0), forKey: "inputBVector")
        matrix?.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        let bias = light - 0.5 * span + steepness * span * pivot
        matrix?.setValue(CIVector(x: bias, y: bias, z: bias, w: 0), forKey: "inputBiasVector")
        let hold = CIFilter(name: "CIColorClamp")
        hold?.setValue(CIVector(x: dark, y: dark, z: dark, w: 0), forKey: "inputMinComponents")
        hold?.setValue(CIVector(x: light, y: light, z: light, w: 1), forKey: "inputMaxComponents")
        return [clamp, blur, matrix, hold].compactMap { $0 }
    }

    /// The bar itself. Takes no clicks.
    // CUSTOM-VIEW: AppKit has no resize handle for a picture; the look is a
    // backdrop filter, which no control offers.
    // DESIGN-TODO: not in Sketch.
    static func makeBar() -> NSView {
        let bar = BarView()
        bar.wantsLayer = true
        bar.layerUsesCoreImageFilters = true
        bar.layer?.backgroundFilters = toneFilters()
        bar.isHidden = true
        return bar
    }

    /// Stands the bar on a picture: the view is the patch the filters look
    /// at, a pill cut out of it is all that shows.
    static func place(_ bar: NSView, on rect: NSRect) {
        bar.frame = lookRect(in: rect)
        (bar as? BarView)?.pillHeight = barRect(in: rect).height
    }

    private final class BarView: NSView {
        var pillHeight: CGFloat = 0 { didSet { needsLayout = true } }
        private let cut = CAShapeLayer()
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            let pill = CGRect(
                x: ResizeHandle.barOffset, y: (bounds.height - pillHeight) / 2, width: 5, height: pillHeight
            )
            cut.path = TaskImages.continuous(pill, 2.5).cgPath
            layer?.mask = cut
        }
    }
}

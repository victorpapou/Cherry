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

    /// The bar itself: it takes its look from what is under it, inverted and
    /// without colour, as the iPhone's home bar does (owner 2026-12-23), so
    /// it reads on a light, a dark and a motley picture alike, and needs no
    /// outline. Takes no clicks.
    // CUSTOM-VIEW: AppKit has no resize handle for a picture; the look is a
    // backdrop filter, which no control offers.
    // DESIGN-TODO: not in Sketch.
    static func makeBar() -> NSView {
        let bar = BarView()
        bar.wantsLayer = true
        bar.layerUsesCoreImageFilters = true
        bar.layer?.cornerRadius = 2.5
        bar.layer?.cornerCurve = .continuous
        bar.layer?.masksToBounds = true
        let grey = CIFilter(name: "CIColorControls")
        grey?.setValue(0, forKey: kCIInputSaturationKey)
        grey?.setValue(2.4, forKey: kCIInputContrastKey)
        let invert = CIFilter(name: "CIColorInvert")
        bar.layer?.backgroundFilters = [grey, invert].compactMap { $0 }
        bar.isHidden = true
        return bar
    }

    private final class BarView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

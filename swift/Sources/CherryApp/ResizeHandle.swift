import AppKit
import CherryUI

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

    /// What the bar looks at: the patch of the picture right behind it and a
    /// few points around, so on an edge it answers to what the bar stands on.
    static let lookWidth: CGFloat = 13
    static let lookMargin: CGFloat = 6

    static func lookRect(in rect: NSRect) -> NSRect {
        let bar = barRect(in: rect)
        return NSRect(
            x: bar.midX - lookWidth / 2, y: bar.minY - lookMargin,
            width: lookWidth, height: bar.height + 2 * lookMargin
        )
    }

    /// The patch as a share of the picture, top-left origin (y down).
    static func lookUnit(in rect: NSRect, flipped: Bool) -> CGRect {
        let look = lookRect(in: rect)
        let y = flipped ? look.minY - rect.minY : rect.maxY - look.maxY
        return CGRect(
            x: (look.minX - rect.minX) / rect.width, y: y / rect.height,
            width: look.width / rect.width, height: look.height / rect.height
        )
    }

    /// Mean perceived brightness (0 black … 1 white) of a share of an image.
    /// An 8 × 8 look is plenty and costs next to nothing.
    static func luma(of image: CGImage, unit: CGRect) -> CGFloat? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let crop = CGRect(x: unit.minX * w, y: unit.minY * h, width: unit.width * w, height: unit.height * h)
            .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !crop.isEmpty, let part = image.cropping(to: crop) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        guard drawn else { return nil }
        var sum: CGFloat = 0
        for i in 0..<64 {
            let a = CGFloat(pixels[i * 4 + 3]) / 255
            guard a > 0 else { sum += 1; continue }
            sum += (0.2126 * CGFloat(pixels[i * 4]) + 0.7152 * CGFloat(pixels[i * 4 + 1])
                + 0.0722 * CGFloat(pixels[i * 4 + 2])) / 255 / a
        }
        return min(sum / 64, 1)
    }

    /// White or black bar for a brightness, with a gap around the middle so
    /// the bar does not blink there: it keeps its colour until the picture
    /// is clearly the other way.
    static func isWhite(forLuma luma: CGFloat, was white: Bool) -> Bool {
        if white { return luma < Layout.handleToneHigh }
        return luma < Layout.handleToneLow
    }

    /// The bar itself: pure white on a dark picture, pure black on a light
    /// one, moving between them smoothly. Takes no clicks.
    // CUSTOM-VIEW: AppKit has no resize handle for a picture.
    // DESIGN-TODO: not in Sketch.
    static func makeBar() -> NSView {
        let bar = BarView()
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 2.5
        bar.layer?.cornerCurve = .continuous
        // A light shadow like the icon's in the settings keeps it on a
        // mid-tone picture (owner 2026-12-23).
        bar.layer?.shadowColor = NSColor.black.cgColor
        bar.layer?.shadowOpacity = 0.35
        bar.layer?.shadowRadius = 3
        bar.layer?.shadowOffset = .zero
        bar.tone = 1
        bar.isHidden = true
        return bar
    }

    static func place(_ bar: NSView, on rect: NSRect) {
        bar.frame = barRect(in: rect)
    }

    static func setTone(_ bar: NSView, _ tone: CGFloat) { (bar as? BarView)?.tone = tone }

    private final class BarView: NSView {
        /// 0 black … 1 white.
        var tone: CGFloat = 1 {
            didSet { layer?.backgroundColor = NSColor(white: tone, alpha: 1).cgColor }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

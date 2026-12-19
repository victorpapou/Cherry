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

    // CUSTOM-VIEW: AppKit has no resize handle for a picture.
    // DESIGN-TODO: not in Sketch.
    static func draw(in rect: NSRect, alpha: CGFloat) {
        let height = min(48, max(16, rect.height / 3))
        let bar = TaskImages.continuous(
            NSRect(x: rect.maxX - 10, y: rect.midY - height / 2, width: 5, height: height), 2.5
        )
        NSColor.black.withAlphaComponent(0.55 * alpha).setFill()
        bar.fill()
        bar.lineWidth = 1
        NSColor.white.withAlphaComponent(0.85 * alpha).setStroke()
        bar.stroke()
    }
}

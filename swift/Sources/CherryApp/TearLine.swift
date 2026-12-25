import AppKit
import CherryUI

/// The dotted tear-off line, from one edge of the page to the other.
// CUSTOM-VIEW: AppKit has no dotted separator.
final class TearLine: NSView {
    static let height: CGFloat = 2

    static func stroke(from x: CGFloat, width: CGFloat, y: CGFloat) {
        let path = NSBezierPath()
        // At both ends 6 pt of clear room, a touch more than between two
        // dots; the step gives a little so that a whole number of them fits
        // (owner 2026-12-23).
        let from = x + 7, run = width - 14
        let step = run / max((run / 6).rounded(), 1)
        path.move(to: NSPoint(x: from, y: y))
        // A hair more, or the last dot, right on the end, is left out.
        path.line(to: NSPoint(x: from + run + 0.1, y: y))
        path.lineWidth = height
        path.lineCapStyle = .round
        path.setLineDash([0, step], count: 2, phase: 0)
        Palette.divider.setStroke()
        path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.stroke(from: 0, width: bounds.width, y: bounds.midY)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

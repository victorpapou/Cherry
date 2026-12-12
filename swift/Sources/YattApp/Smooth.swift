import AppKit
import SwiftUI

/// Every rounded corner in the app is continuous (owner 2026-12-13, a rule):
/// draw with these, and set `cornerCurve = .continuous` on rounded layers.
extension NSBezierPath {
    static func smooth(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(cgPath: RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath)
    }

    /// Ends of different roundness, as the halves of a split button have.
    static func smooth(_ rect: NSRect, left: CGFloat, right: CGFloat) -> NSBezierPath {
        NSBezierPath(cgPath: UnevenRoundedRectangle(
            topLeadingRadius: left, bottomLeadingRadius: left,
            bottomTrailingRadius: right, topTrailingRadius: right, style: .continuous
        ).path(in: rect).cgPath)
    }
}

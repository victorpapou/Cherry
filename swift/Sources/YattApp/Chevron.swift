import AppKit

/// Every chevron in the app: round ends and a soft, continuous bend at the
/// point, no sharp join (owner 2026-12-13).
extension NSBezierPath {
    /// Points down in a flipped view; `flip` turns it up.
    static func chevron(center: NSPoint, width: CGFloat, height: CGFloat, flip: Bool = false) -> NSBezierPath {
        let way: CGFloat = flip ? -1 : 1
        let half = width / 2
        let bend: CGFloat = 0.45
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: center.x + x, y: center.y + y * way) }
        let path = NSBezierPath()
        path.move(to: point(-half, -height / 2))
        path.line(to: point(-half * bend, height / 2 - height * bend))
        path.curve(
            to: point(half * bend, height / 2 - height * bend),
            controlPoint1: point(-half * bend * 0.25, height / 2 - height * bend * 0.25),
            controlPoint2: point(half * bend * 0.25, height / 2 - height * bend * 0.25)
        )
        path.line(to: point(half, -height / 2))
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }
}

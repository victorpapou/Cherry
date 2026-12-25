import AppKit
import CherryUI

/// The text selection as VS Code draws it (owner 2026-12-13): each line's run
/// of letters on its own plate, outer corners round, lines that touch joined
/// with a rounded inner corner.
@MainActor
enum SoftSelection {
    static let radius: CGFloat = 4

    /// The rects of `range`'s glyphs, one a line, in the view's coordinates.
    static func rects(_ view: NSTextView, _ range: NSRange) -> [NSRect] {
        guard range.length > 0, let manager = view.textLayoutManager,
              let content = manager.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length),
              let span = NSTextRange(location: start, end: end)
        else { return [] }
        let origin = view.textContainerOrigin
        var rects: [NSRect] = []
        manager.enumerateTextSegments(in: span, type: .standard, options: []) { _, rect, _, _ in
            // An empty line still shows that it is taken.
            var line = rect.offsetBy(dx: origin.x, dy: origin.y)
            line.size.width = max(line.width, 5)
            if let last = rects.last, abs(last.minY - line.minY) < 1 {
                rects[rects.count - 1] = last.union(line)
            } else {
                rects.append(line)
            }
            return true
        }
        return rects.map { $0.insetBy(dx: -1.5, dy: 0) }
    }

    static func path(_ rects: [NSRect]) -> CGPath {
        let path = CGMutablePath()
        let r = radius
        for (index, rect) in rects.enumerated() {
            func neighbour(_ offset: Int) -> NSRect? {
                guard rects.indices.contains(index + offset) else { return nil }
                let other = rects[index + offset]
                let gap = offset < 0 ? rect.minY - other.maxY : other.minY - rect.maxY
                return abs(gap) < 1.5 && other.minX < rect.maxX && other.maxX > rect.minX ? other : nil
            }
            let above = neighbour(-1), below = neighbour(1)
            func covers(_ other: NSRect?, _ x: CGFloat) -> Bool {
                other.map { $0.minX <= x + 0.5 && $0.maxX >= x - 0.5 } ?? false
            }
            let tl = covers(above, rect.minX) ? 0 : r, tr = covers(above, rect.maxX) ? 0 : r
            let bl = covers(below, rect.minX) ? 0 : r, br = covers(below, rect.maxX) ? 0 : r
            path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: tr)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: br)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: bl)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: tl)
            path.closeSubpath()
            // Where a longer neighbour runs past this line, the step between
            // them is rounded too.
            func fillet(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + dx * r, y: y))
                path.addQuadCurve(to: CGPoint(x: x, y: y + dy * r), control: CGPoint(x: x, y: y))
                path.closeSubpath()
            }
            if let above {
                if above.minX < rect.minX - r { fillet(rect.minX, rect.minY, -1, 1) }
                if above.maxX > rect.maxX + r { fillet(rect.maxX, rect.minY, 1, 1) }
            }
            if let below {
                if below.minX < rect.minX - r { fillet(rect.minX, rect.maxY, -1, -1) }
                if below.maxX > rect.maxX + r { fillet(rect.maxX, rect.maxY, 1, -1) }
            }
        }
        return path
    }

    /// Under what a search found: solid, so the words stand out on it.
    static let found = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 0.24)
            : NSColor(srgbRed: 1, green: 0.84, blue: 0, alpha: 0.38)
    }

    /// Paints the found letters in the strongest ink, leaving the text's own
    /// colours as they were everywhere else and once the search is gone.
    static func light(_ view: NSTextView, _ query: String) {
        guard let manager = view.textLayoutManager, let content = manager.textContentManager
        else { return }
        manager.removeRenderingAttribute(.foregroundColor, for: manager.documentRange)
        let strong = NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
        }
        for hit in query.isEmpty ? [] : matches(view, query) {
            guard let start = content.location(content.documentRange.location, offsetBy: hit.location),
                  let end = content.location(start, offsetBy: hit.length),
                  let range = NSTextRange(location: start, end: end)
            else { continue }
            manager.addRenderingAttribute(.foregroundColor, value: strong, for: range)
        }
        view.needsDisplay = true
    }

    /// The lines of a sign standing on the yellow: the brightest of it.
    static let foundInk = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.86, blue: 0.2, alpha: 0.6)
            : NSColor(srgbRed: 0.62, green: 0.45, blue: 0, alpha: 0.6)
    }

    /// Every place `query` stands in `view`'s text.
    static func matches(_ view: NSTextView, _ query: String) -> [NSRange] {
        let text = view.string as NSString
        var hits: [NSRange] = []
        var from = 0
        while from < text.length {
            let hit = text.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: text.length - from))
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            hits.append(hit)
            from = NSMaxRange(hit)
        }
        return hits
    }

    /// One fill over all pieces, so overlaps are not darker.
    static func fill(_ rects: [NSRect], _ color: NSColor) {
        guard !rects.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.addPath(path(rects))
        context.fillPath(using: .winding)
        context.restoreGState()
    }

    static func ink(in window: NSWindow?) -> NSColor {
        window?.isKeyWindow == false
            ? .labelColor.withAlphaComponent(0.1)
            : Palette.accent.withAlphaComponent(0.34)
    }

    /// AppKit's own highlight lives in a private view over the text.
    static func hush(_ view: NSView) {
        for sub in view.subviews where String(describing: type(of: sub)) == "_NSTextSelectionView" {
            sub.alphaValue = 0
        }
    }
}

/// A view whose pointer is not what the text under it would set.
@MainActor
protocol PointerZones: NSView {
    /// The pointer at `point` (the window's), or nil to leave it to the text.
    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor?
}

/// AppKit's text views set the I-beam over and over, on their own: on a move,
/// a redraw, a change of the text, and through whatever lies over them. Setting
/// ours after it made the two flicker, so the I-beam is answered where it is
/// set. It also answers ⌥ with the crosshair of a rectangular selection, which
/// the app has no use for.
extension NSCursor {
    @MainActor
    static func guardPointer() {
        guard let set = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.set)),
              let mine = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.cherrySet))
        else { return }
        method_exchangeImplementations(set, mine)
    }

    /// What the zones under `point` of `window` say, the nearest first.
    @MainActor
    static func zone(in window: NSWindow, at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? {
        guard let frame = window.contentView?.superview else { return nil }
        var view = frame.hitTest(point)
        while let here = view {
            if let cursor = (here as? PointerZones)?.pointer(at: point, flags: flags) { return cursor }
            view = here.superview
        }
        return nil
    }

    @MainActor @objc private func cherrySet() {
        var cursor = self
        // A drag keeps the I-beam it started with.
        if cursor === NSCursor.iBeam || cursor === NSCursor.crosshair, NSEvent.pressedMouseButtons == 0,
           let window = NSApp?.window(withWindowNumber: NSWindow.windowNumber(
               at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0
           )),
           let zoned = NSCursor.zone(
               in: window, at: window.mouseLocationOutsideOfEventStream, flags: NSEvent.modifierFlags
           ) {
            cursor = zoned
        }
        if cursor === NSCursor.crosshair { cursor = .iBeam }
        // Exchanged: this calls the system's own `set`.
        cursor.cherrySet()
    }
}

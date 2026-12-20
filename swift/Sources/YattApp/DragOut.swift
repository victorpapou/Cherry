import AppKit
import YattFFIBindings
import YattUI

/// The card past the window's edge: its picture, see-through, in a small
/// window of its own that rides under the mouse. Nothing is carried to other
/// apps and nothing is copied (owner 2026-12-20); let go out there, the tasks
/// go home.
@MainActor
final class DragOut {
    private static let see: CGFloat = 0.7
    private static let margin: CGFloat = 20

    private let panel: NSPanel
    /// The picture's bottom-left corner from the mouse.
    private let offset: NSPoint

    /// Markdown's task list: what a paste into Notion turns into to-dos
    /// (two bare brackets only work typed).
    static func line(_ row: TaskRow, under root: TaskRow) -> String {
        String(repeating: "  ", count: Int(row.depth - root.depth)) + (row.done ? "- [x] " : "- [ ] ") + row.title
    }

    /// `card` is the card's rect in `view`, `point` the mouse on the screen.
    init?(face: NSView, card: NSRect, at point: NSPoint, in view: NSView) {
        guard let window = view.window else { return nil }
        let margin = Self.margin, see = Self.see
        let words = face.bitmapImageRepForCachingDisplay(in: face.bounds)
        // The picture ignores alpha: the faded-out checkbox would show
        // under the handle.
        let faded = face.subviews.filter { $0.alphaValue < 0.5 && !$0.isHidden }
        faded.forEach { $0.isHidden = true }
        words.map { face.cacheDisplay(in: face.bounds, to: $0) }
        faded.forEach { $0.isHidden = false }
        let size = NSSize(width: card.width + 2 * margin, height: card.height + 2 * margin)
        var fill = NSColor.windowBackgroundColor, rim = NSColor.separatorColor
        face.effectiveAppearance.performAsCurrentDrawingAppearance {
            fill = NSColor(cgColor: Palette.contentBG.cgColor) ?? fill
            rim = NSColor(cgColor: NSColor.labelColor.withAlphaComponent(0.08).cgColor) ?? rim
        }
        let picture = NSImage(size: size, flipped: false) { _ in
            let body = NSRect(x: margin, y: margin, width: card.width, height: card.height)
            let shape = NSBezierPath.smooth(body, radius: Layout.cardRadius)
            NSGraphicsContext.current?.cgContext.setAlpha(see)
            NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
            shadow.shadowBlurRadius = 16
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.set()
            fill.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            shape.addClip()
            words?.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            rim.setStroke()
            shape.lineWidth = 2
            shape.stroke()
            NSGraphicsContext.current?.cgContext.endTransparencyLayer()
            return true
        }
        let onScreen = window.convertToScreen(view.convert(card.insetBy(dx: -margin, dy: -margin), to: nil))
        offset = NSPoint(x: onScreen.minX - point.x, y: onScreen.minY - point.y)
        panel = NSPanel(contentRect: onScreen, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        let shown = NSImageView(frame: NSRect(origin: .zero, size: size))
        shown.image = picture
        panel.contentView = shown
        panel.orderFrontRegardless()
    }

    func move(to point: NSPoint) {
        panel.setFrameOrigin(NSPoint(x: point.x + offset.x, y: point.y + offset.y))
    }

    func close() { panel.orderOut(nil) }
}

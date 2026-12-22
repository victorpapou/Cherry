import AppKit
import YattFFIBindings
import YattUI

/// An app that throws dropped text away and is written to another way.
@MainActor
struct DropTarget {
    /// Tried in turn as the tasks are let go outside the window.
    static let all = [NotionSend.target]

    /// The card has left the window.
    var wake: @MainActor () -> Void
    /// The rows' ids, the columns and the mouse on the screen; `true` if the
    /// tasks were taken.
    var take: @MainActor (_ ids: [String], _ editors: [ColumnTextView], _ screen: NSPoint) -> Bool
}

/// The system's own drag, under way while the card is out of the window: the
/// tasks travel as text and any app that takes text gets them (owner
/// 2026-12-22). Within Cherry the drag offers nothing: there the board's own
/// card is dropped.
@MainActor
final class TextCarrier: NSObject, NSDraggingSource {
    private let moved: () -> Void
    private let ended: () -> Void

    init(moved: @escaping () -> Void, ended: @escaping () -> Void) {
        self.moved = moved
        self.ended = ended
    }

    func begin(_ text: String, from view: NSView, event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: text as NSString)
        // Nothing to see: `DragOut` draws the card.
        let at = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(origin: at, size: NSSize(width: 1, height: 1)), contents: NSImage(size: NSSize(width: 1, height: 1)))
        let session = view.beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { moved() }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { ended() }
}

/// The card past the window's edge: its picture, see-through, in a small
/// window of its own that rides under the mouse. The tasks go home on the
/// board; what is dropped is a copy.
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

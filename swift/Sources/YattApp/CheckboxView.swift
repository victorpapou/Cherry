import AppKit
import YattUI

/// Checkbox appearance per `design/tokens.md` §4.
enum CheckboxState {
    case unchecked
    case checked
    case placeholder
}

/// 16 × 16 checkbox, radius 4, drawn per `design/tokens.md` §4.
///
/// Used by the detail pane rows (phase 4). Board columns draw their own
/// checkbox inside the text line, where no view can be attached.
final class CheckboxView: NSView {
    private let state: CheckboxState

    init(frame: CGRect, state: CheckboxState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        // Continuous corners via the layer (tokens: radius 4).
        layer?.cornerRadius = Layout.checkboxRadius
        layer?.cornerCurve = .continuous
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        applyTheme()
        // The fill lives on a CALayer (static cgColor): re-resolve it when
        // the theme or the system colors (e.g. accent) change.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemColorsChanged),
            name: NSColor.systemColorsDidChangeNotification,
            object: nil
        )

    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The layer fill is a static cgColor; re-resolve it per appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    @objc private func systemColorsChanged() {
        applyTheme()
        needsDisplay = true
    }

    private func applyTheme() {
        // Resolve in the view's effective appearance: a bare
        // `dynamic.cgColor` may resolve in a stale NSAppearance.current.
        func resolved(_ color: NSColor) -> CGColor {
            var cg: CGColor?
            effectiveAppearance.performAsCurrentDrawingAppearance {
                cg = color.cgColor
            }
            return cg ?? color.cgColor
        }
        switch state {
        case .unchecked:
            layer?.backgroundColor = resolved(Palette.checkboxOffFill)
        case .checked:
            layer?.backgroundColor = resolved(Palette.checkboxOn)
        case .placeholder:
            layer?.backgroundColor = nil
        }
    }

    // CUSTOM-VIEW: existing Phase-1 checkbox. AGENTS §6.1 schedules the
    // rewrite on a native `NSButton` as a separate task.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Sketch: рамка 1.5 Inside (BB52AB61, DC7F33F1) — путь на 0.75 от
        // края, штрих 1.5 закрывает полосу 0…1.5 от края.
        let inset = Layout.checkboxBorderWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = TaskImages.continuous(rect, Layout.checkboxRadius)

        switch state {
        case .placeholder:
            Palette.checkboxInactiveBorder.setStroke()
            path.lineWidth = Layout.checkboxBorderWidth
            path.stroke()
        case .unchecked:
            Palette.checkboxOffBorder.setStroke()
            path.lineWidth = Layout.checkboxBorderWidth
            path.stroke()
        case .checked:
            // The fill lives on the layer; the rim and the tick are drawn.
            Palette.checkboxOnRim.setStroke()
            path.lineWidth = Layout.checkboxBorderWidth
            path.stroke()
            Self.drawTick(in: bounds, flipped: isFlipped)
        }
    }

    /// The tick measured off the owner's picture (2026-12-13): a white
    /// 2 pt round stroke in the 16 pt box.
    static func drawTick(in rect: NSRect, flipped: Bool) {
        let k = rect.width / 16
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * k, y: flipped ? rect.minY + y * k : rect.maxY - y * k)
        }
        let tick = NSBezierPath()
        tick.move(to: point(4.2, 8.4))
        tick.line(to: point(7, 11.4))
        tick.line(to: point(11.8, 4.7))
        tick.lineWidth = 2 * k
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        Palette.checkmark.setStroke()
        tick.stroke()
    }
}

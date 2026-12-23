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

    /// The same square, enlarged as a whole from the 16 pt original: the
    /// pane's and the bar's big boxes draw through it.
    static func drawEnlarged(
        in rect: CGRect, state: CheckboxState, tick: CGFloat = 1,
        flipped: Bool, appearance: NSAppearance, in context: CGContext
    ) {
        let scale = rect.width / Layout.checkboxSize
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        drawSquare(
            in: CGRect(x: 0, y: 0, width: Layout.checkboxSize, height: Layout.checkboxSize),
            state: state, tick: tick, flipped: flipped, appearance: appearance, in: context,
            radius: Layout.titleCheckboxRadius * Layout.checkboxSize / Layout.titleCheckboxSize
        )
        context.restoreGState()
    }

    /// The square box itself, into any CGContext, colours resolved in the
    /// given appearance: the one drawing behind the board's rows, the pane's
    /// pinned box and the bar's own box (owner 2026-12-21: the checkbox is
    /// the plain square again, the glass circle is out).
    static func drawSquare(
        in rect: CGRect, state: CheckboxState, tick: CGFloat = 1,
        flipped: Bool, appearance: NSAppearance, in context: CGContext,
        radius: CGFloat = Layout.checkboxRadius
    ) {
        // Sketch: рамка 1.5 Inside (BB52AB61, DC7F33F1) — путь на 0.75 от
        // края, штрих 1.5 закрывает полосу 0…1.5 от края.
        // The empty line's bare frame is a whole point, a filled box's half.
        let borderWidth = state == .placeholder ? Layout.checkboxBareBorderWidth : Layout.checkboxBorderWidth
        let borderInset = borderWidth / 2
        let path = TaskImages.continuous(rect, radius).cgPath
        let border = TaskImages.continuous(
            rect.insetBy(dx: borderInset, dy: borderInset), radius - borderInset
        ).cgPath

        func resolved(_ color: NSColor) -> CGColor {
            var cg: CGColor?
            appearance.performAsCurrentDrawingAppearance {
                cg = color.cgColor
            }
            return cg ?? color.cgColor
        }

        context.saveGState()
        switch state {
        case .unchecked:
            context.setFillColor(resolved(Palette.checkboxOffFill))
            context.addPath(path)
            context.fillPath()
            context.setStrokeColor(resolved(Palette.checkboxOffBorder))
        case .checked:
            context.setFillColor(resolved(Palette.checkboxOn))
            context.addPath(path)
            context.fillPath()
            // Live Sketch (2026-12-11): one fill, no separate 5 % highlight.
            context.setStrokeColor(resolved(Palette.checkboxOnRim))
        case .placeholder:
            context.setStrokeColor(resolved(Palette.checkboxInactiveBorder))
        }
        context.setLineWidth(borderWidth)
        context.addPath(border)
        context.strokePath()
        context.restoreGState()

        if state == .checked, tick > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: flipped)
            drawTick(in: rect, flipped: flipped, progress: tick)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// The tick measured off the owner's picture (2026-12-13): a white
    /// 2 pt round stroke in the 16 pt box.
    static func drawTick(in rect: NSRect, flipped: Bool, progress: CGFloat = 1, width: CGFloat? = nil) {
        guard progress > 0 else { return }
        // The sign sits a little inside the glyph's own room, and thinner
        // (owner 2026-12-23).
        let inner = rect.insetBy(dx: rect.width * 0.05, dy: rect.height * 0.05)
        let k = inner.width / 16
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: inner.minX + x * k, y: flipped ? inner.minY + y * k : inner.maxY - y * k)
        }
        let tick = NSBezierPath()
        tick.move(to: point(4.2, 8.4))
        // Written as by a pen: the short stroke, then the long one.
        let short: CGFloat = 4.1, long: CGFloat = 8.24
        let drawn = min(1, progress) * (short + long)
        let first = min(1, drawn / short)
        tick.line(to: point(4.2 + 2.8 * first, 8.4 + 3 * first))
        if drawn > short {
            let second = (drawn - short) / long
            tick.line(to: point(7 + 4.8 * second, 11.4 - 6.7 * second))
        }
        tick.lineWidth = width ?? 1.75 * k
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        Palette.checkmark.setStroke()
        tick.stroke()
    }
}

/// What a column's checkboxes are doing between two states (owner
/// 2026-12-13): the fill comes in softly, a check presses the box to .9 and
/// lets it spring back while the tick is written.
@MainActor
final class CheckboxMotion {
    struct Frame {
        var state: CheckboxState
        var from: CheckboxState?
        var progress: CGFloat = 1
        var tick: CGFloat = 1
        var scale: CGFloat = 1

        init(_ state: CheckboxState) { self.state = state }
    }

    private struct Change {
        let from: CheckboxState
        let start: CFTimeInterval
        /// The editor where the change was made: the press plays there alone,
        /// the other editors only crossfade into the new state.
        let home: ObjectIdentifier
    }

    private static let length: CFTimeInterval = 0.32
    /// Shared by the columns: a checked task that moves to another one
    /// finishes its motion there.
    private static var states: [AnyHashable: CheckboxState] = [:]
    private static var changes: [AnyHashable: Change] = [:]

    private let born = CACurrentMediaTime()
    private var frames: Frames?
    private weak var view: NSView?

    func frame(for id: AnyHashable, state: CheckboxState, born typed: Bool, redraw view: NSView) -> Frame {
        let now = CACurrentMediaTime()
        // Nothing moves while the window is first being filled.
        let previous = Self.states[id] ?? (typed && now - born > 1 ? .placeholder : state)
        Self.states[id] = state
        if previous != state, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            Self.changes[id] = Change(from: previous, start: now, home: ObjectIdentifier(self))
        }
        var frame = Frame(state)
        guard let change = Self.changes[id] else { return frame }
        let t = now - change.start
        guard t < Self.length else {
            Self.changes[id] = nil
            return frame
        }
        frame.from = change.from
        frame.progress = Self.eased(t / 0.11)
        if state == .checked {
            frame.tick = Self.eased((t - 0.035) / 0.14)
            if change.home == ObjectIdentifier(self) {
                let press = 0.05
                let depth: Double = t < press
                    ? Self.eased(t / press)
                    : exp(-(t - press) * 18) * cos((t - press) * 38)
                frame.scale = 1 - 0.1 * depth
            }
        }
        run(redraw: view)
        return frame
    }

    private static func eased(_ t: Double) -> CGFloat {
        let p = min(1, max(0, t))
        return 1 - pow(1 - p, 3)
    }

    private func run(redraw view: NSView) {
        self.view = view
        guard frames == nil else { return }
        frames = Frames { [weak self] in self?.step() }
    }

    private func step() {
        view?.needsDisplay = true
        let now = CACurrentMediaTime()
        if view == nil || !Self.changes.values.contains(where: { now - $0.start < Self.length + 0.05 }) {
            frames?.stop()
            frames = nil
        }
    }
}

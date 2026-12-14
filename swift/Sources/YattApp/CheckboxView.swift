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
    static func drawTick(in rect: NSRect, flipped: Bool, progress: CGFloat = 1, width: CGFloat? = nil) {
        guard progress > 0 else { return }
        let k = rect.width / 16
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * k, y: flipped ? rect.minY + y * k : rect.maxY - y * k)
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
        tick.lineWidth = width ?? 2 * k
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
        /// When the change under way began; `nil` at rest.
        var began: CFTimeInterval?

        init(_ state: CheckboxState) { self.state = state }
    }

    private struct Change {
        let from: CheckboxState
        let start: CFTimeInterval
    }

    private static let length: CFTimeInterval = 0.32
    /// Shared by the columns: a checked task that moves to another one
    /// finishes its motion there.
    private static var states: [AnyHashable: CheckboxState] = [:]
    private static var changes: [AnyHashable: Change] = [:]

    private let born = CACurrentMediaTime()
    private var frames: Frames?
    private weak var view: NSView?

    func frame(for id: AnyHashable, state: CheckboxState, born typed: Bool) -> Frame {
        let now = CACurrentMediaTime()
        // Nothing moves while the window is first being filled.
        let previous = Self.states[id] ?? (typed && now - born > 1 ? .placeholder : state)
        Self.states[id] = state
        if previous != state, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            Self.changes[id] = Change(from: previous, start: now)
        }
        guard let change = Self.changes[id] else { return Frame(state) }
        let t = now - change.start
        guard t < Self.length else {
            Self.changes[id] = nil
            return Frame(state)
        }
        var frame = Self.pose(state, from: change.from, at: t)
        frame.began = change.start
        return frame
    }

    /// The box `t` seconds into its change.
    static func pose(_ state: CheckboxState, from: CheckboxState, at t: CFTimeInterval) -> Frame {
        var frame = Frame(state)
        frame.from = from
        frame.progress = eased(t / 0.11)
        if state == .checked {
            frame.tick = eased((t - 0.035) / 0.14)
            let press = 0.05
            let depth: Double = t < press
                ? eased(t / press)
                : exp(-(t - press) * 18) * cos((t - press) * 38)
            frame.scale = 1 - 0.1 * depth
        }
        return frame
    }

    // MARK: - Played by the render server

    /// The boxes now moving, each a layer above the painted column.
    private var sprites: [AnyHashable: CALayer] = [:]

    /// Plays the rest of a change as a layer over `view`, each of its frames
    /// painted ahead by `paint`: the column is not repainted while it runs.
    func play(
        _ id: AnyHashable, _ moving: Frame, at rect: CGRect, over view: NSView,
        paint: (Frame, CGContext, CGRect) -> Void
    ) {
        guard let ground = view.layer, let from = moving.from, let began = moving.began else { return }
        let room = rect.insetBy(dx: -2, dy: -2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let sprite = sprites[id], sprite.name == "\(began)" {
            sprite.frame = room
            return
        }
        sprites[id]?.removeFromSuperlayer()
        let count = Int((Self.length * 120).rounded(.up))
        let images = (0..<count).compactMap { step in
            Self.image(of: room.size, over: view) { context in
                paint(Self.pose(moving.state, from: from, at: Double(step) / 120), context,
                      CGRect(origin: CGPoint(x: 2, y: 2), size: rect.size))
            }
        }
        guard let last = images.last else { return }
        let sprite = CALayer()
        sprite.name = "\(began)"
        sprite.frame = room
        sprite.contents = last
        sprite.contentsScale = view.window?.backingScaleFactor ?? 2
        let play = CAKeyframeAnimation(keyPath: "contents")
        play.values = images
        play.calculationMode = .discrete
        play.keyTimes = (0...images.count).map { NSNumber(value: Double($0) / Double(images.count)) }
        play.duration = Self.length
        play.beginTime = sprite.convertTime(began, from: nil)
        play.fillMode = .both
        play.isRemovedOnCompletion = false
        ground.addSublayer(sprite)
        sprite.add(play, forKey: "play")
        sprites[id] = sprite
        let left = max(0, began + Self.length - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self, weak view] in
            MainActor.assumeIsolated {
                guard let self, self.sprites[id] === sprite else { return }
                // The column draws the box at rest before the layer goes.
                view?.needsDisplay = true
                view?.displayIfNeeded()
                sprite.removeFromSuperlayer()
                self.sprites[id] = nil
            }
        }
    }

    /// A picture of what `paint` draws in a flipped space of `size`.
    static func image(of size: CGSize, over view: NSView, paint: (CGContext) -> Void) -> CGImage? {
        let scale = view.window?.backingScaleFactor ?? 2
        guard let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded(.up)),
            height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
            space: view.window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { paint(context) }
        return context.makeImage()
    }

    private static func eased(_ t: Double) -> CGFloat {
        let p = min(1, max(0, t))
        return 1 - pow(1 - p, 3)
    }

    /// Where the column is veiled (focus, search, cut) the box must stay
    /// under the veil: it is repainted each frame instead.
    func run(redraw view: NSView) {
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

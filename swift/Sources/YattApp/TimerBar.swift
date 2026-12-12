import AppKit
import YattFFIBindings
import YattUI

/// The timer in the footer: one glass island. The stopwatch and the
/// pomodoro are two modes apart (owner 2026-12-12, as in v1): at rest both
/// buttons stand in it, while one mode goes only its controls stay.
final class TimerBar: NSView {
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkip: (() -> Void)?
    /// The chevron: the durations menu, anchored to the view given.
    var onMenu: ((NSView) -> Void)?

    static let height: CGFloat = 36

    private let island = Capsule()

    private let start = CapsuleButton()
    private let tomato = CapsuleButton()
    private let chevron = CapsuleButton()
    /// The mode that goes: pause or resume with its clock, skip, stop.
    private let clock = CapsuleButton()
    private let skip = CapsuleButton()
    private let stop = CapsuleButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(island)
        start.run = { [weak self] in self?.onPlay?() }
        tomato.run = { [weak self] in self?.onPomodoro?() }
        chevron.run = { [weak self] in
            guard let self else { return }
            onMenu?(chevron)
        }
        clock.run = { [weak self] in self?.onPlay?() }
        skip.run = { [weak self] in self?.onSkip?() }
        stop.run = { [weak self] in self?.onStop?() }
        start.set(symbol: "play.fill", title: nil, tip: "Секундомер")
        tomato.set(symbol: nil, title: SymbolName.tomato, tip: "Помидор")
        chevron.set(symbol: "chevron.down", title: nil, tip: "Длительности", size: 9)
        chevron.fixedWidth = 20
        chevron.padding.right = 2
        chevron.tint = Palette.textSecondary
        tomato.fixedWidth = TimerBar.height - 6
        tomato.padding.left = 2
        skip.set(symbol: "forward.end.fill", title: nil, tip: "Пропустить перерыв")
        stop.set(symbol: "stop.fill", title: nil, tip: "Стоп")
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ state: TimerState?) {
        if let state, state.phase != .idle {
            let isPomodoro = state.mode == .pomodoro
            let onBreak = isPomodoro && state.phase != .work
            let time = formatClock(isPomodoro ? state.remainingMs ?? 0 : state.elapsedMs)
            let mark = isPomodoro ? (onBreak ? "Перерыв " : "\(SymbolName.tomato) ") : ""
            clock.set(
                symbol: state.isRunning ? "pause.fill" : "play.fill", title: mark + time,
                tip: state.isRunning ? "Пауза" : "Продолжить"
            )
            island.divided = nil
            tomato.join(nil)
            chevron.join(nil)
            island.items = [clock] + (onBreak ? [skip] : []) + [stop] + (isPomodoro ? [chevron] : [])
        } else {
            island.divided = start
            // One button to the eye, two to the click (owner 2026-12-12).
            tomato.join(chevron)
            chevron.join(tomato)
            island.items = [start, tomato, chevron]
        }
        needsLayout = true
        superview?.needsLayout = true
    }

    /// The chevron points back while its menu is open.
    var menuOpen = false {
        didSet { chevron.turn(menuOpen) }
    }

    /// The width the content asks for.
    var fittingWidth: CGFloat { island.width }

    override func layout() {
        super.layout()
        island.frame = bounds
        island.needsLayout = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

/// A symbol drawn in the middle, which can turn about it.
private final class GlyphView: NSView {
    var image: NSImage? {
        didSet { needsDisplay = true }
    }
    var pointSize: CGFloat = 12
    var tint = NSColor.labelColor {
        didSet { needsDisplay = true }
    }
    /// Degrees; animatable.
    @objc dynamic var angle: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "angle" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Size and colour in one: a second configuration drops the first.
        let look = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(.init(hierarchicalColor: tint))
        guard let glyph = image?.withSymbolConfiguration(look) else { return }
        let turn = NSAffineTransform()
        turn.translateX(by: bounds.midX, yBy: bounds.midY)
        turn.rotate(byDegrees: angle)
        turn.concat()
        glyph.draw(in: NSRect(
            x: -glyph.size.width / 2, y: -glyph.size.height / 2,
            width: glyph.size.width, height: glyph.size.height
        ))
    }
}

/// A button of its own: the whole tile takes the click, the hover fill stands
/// 4 pt inside the island (owner 2026-12-12).
private final class CapsuleButton: NSView {
    var run: (() -> Void)?
    var onHover: (() -> Void)?
    var isHovered: Bool { hovered }
    /// On its way out of the island: seen, but deaf.
    var leaving = false
    /// The fill's width, when the glyph does not set it.
    var fixedWidth: CGFloat?
    /// Room beside the glyph, inside the fill.
    var padding = NSEdgeInsets()
    var tint = Palette.textPrimary {
        didSet { icon.tint = tint }
    }
    /// Where the fill and the glyph go inside the zone.
    var face = NSRect.zero {
        didSet { needsLayout = true }
    }

    private(set) weak var partner: CapsuleButton?
    private let fill = FillView()
    private let icon = GlyphView()
    private let label = NSTextField(labelWithString: "")
    private var hovered = false { didSet { paint(); partner?.paint(); onHover?() } }
    private var pressed = false { didSet { paint() } }

    /// Shares one fill with `other`, each rounded on its outer side only.
    func join(_ other: CapsuleButton?) {
        partner = other
        needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill.alphaValue = 0
        [fill, icon, label].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(symbol: String?, title: String?, tip: String, size: CGFloat = 12) {
        icon.pointSize = size
        icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: tip) }
        icon.tint = tint
        label.attributedStringValue = NSAttributedString(string: title ?? "", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: Palette.textPrimary,
        ])
        toolTip = tip
        setAccessibilityLabel(tip)
        needsLayout = true
    }

    /// Turns the glyph round, or back.
    func turn(_ over: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            icon.animator().angle = over ? 180 : 0
        }
    }

    private var iconWidth: CGFloat {
        let look = NSImage.SymbolConfiguration(pointSize: icon.pointSize, weight: .semibold)
        return icon.image?.withSymbolConfiguration(look).map { ceil($0.size.width) } ?? 0
    }
    private var labelWidth: CGFloat {
        label.stringValue.isEmpty ? 0 : ceil(label.attributedStringValue.size().width) + 4
    }
    private var between: CGFloat { iconWidth > 0 && labelWidth > 0 ? 3 : 0 }

    var width: CGFloat { fixedWidth ?? max(28, iconWidth + between + labelWidth + 16) }

    override func layout() {
        super.layout()
        fill.frame = face
        fill.inner = partner.map { $0.frame.minX > frame.minX ? .right : .left }
        var x = (face.midX + (padding.left - padding.right) / 2
            - (iconWidth + between + labelWidth) / 2).rounded()
        icon.frame = NSRect(x: x, y: face.minY, width: iconWidth, height: face.height)
        x += iconWidth + between
        let height = label.fittingSize.height
        label.frame = NSRect(x: x, y: face.midY - height / 2, width: labelWidth, height: height)
    }

    fileprivate func paint() {
        let shared: CGFloat = partner?.hovered == true ? 0.06 : 0
        Glide.alpha(fill, to: pressed ? 0.18 : hovered ? 0.12 : shared, law: Tuning.drag)
    }

    // The tile is one target: its picture and text are not.
    override func hitTest(_ point: NSPoint) -> NSView? { !leaving && frame.contains(point) ? self : nil }
    override var mouseDownCanMoveWindow: Bool { false }
    /// A click counts while the durations menu holds the keyboard.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseDragged(with event: NSEvent) {
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { run?() }
    }

    override func accessibilityPerformPress() -> Bool {
        run?()
        return true
    }
}

/// The hover fill: round, but for the corners that face the other half of a
/// split button (owner's reference 2026-12-12).
private final class FillView: NSView {
    enum Side { case left, right }
    var inner: Side? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let outer = bounds.height / 2
        let left = inner == .left ? 2 : outer
        let right = inner == .right ? 2 : outer
        let path = NSBezierPath.smooth(bounds, left: left, right: right)
        NSColor.labelColor.setFill()
        path.fill()
    }
}

/// One glass island holding buttons side by side, the buttons inside the
/// glass so that it answers their press.
private final class Capsule: NSView {
    private static let inset: CGFloat = 4
    private static let ruleRoom: CGFloat = 5
    private static let split: CGFloat = 1
    private let surface: NSView
    private let buttons = NSView()
    private let rule = NSBox()
    /// A rule stands after this button.
    var divided: CapsuleButton?

    var items: [CapsuleButton] = [] {
        didSet {
            // The clock shows every second: a button put back under the
            // mouse would lose its click.
            guard items != oldValue else { return }
            let moving = window != nil
            // Those that leave melt where they stood, those that come appear.
            for item in oldValue where !items.contains(item) {
                item.leaving = true
                guard moving else {
                    item.removeFromSuperview()
                    continue
                }
                Glide.alpha(item, to: 0, law: Tuning.drag) { [weak item] in
                    if item?.leaving == true { item?.removeFromSuperview() }
                }
            }
            for item in items {
                let fresh = item.superview == nil || item.leaving
                item.leaving = false
                buttons.addSubview(item)
                item.onHover = { [weak self] in self?.fadeRule() }
                if fresh, moving, !oldValue.isEmpty {
                    if !Glide.isMoving(item) { item.alphaValue = 0 }
                    Glide.alpha(item, to: 1)
                } else {
                    item.alphaValue = 1
                }
            }
            needsLayout = true
        }
    }

    /// The rule gives way to a fill that comes up beside it.
    private func fadeRule() {
        guard let divided, let at = items.firstIndex(of: divided) else { return }
        // Only the two it stands between.
        let near = items[at...].prefix(2).contains(where: \.isHovered)
        Glide.alpha(rule, to: near ? 0 : 1, law: Tuning.drag)
    }

    /// The room each button's zone takes, the margins and the rule in it.
    private var zones: [CGFloat] {
        items.enumerated().map { index, item in
            item.width
                + (index > 0 && items[index - 1] === item.partner ? Self.split : 0)
                + (index == 0 ? Self.inset : 0)
                + (index == items.count - 1 ? Self.inset : 0)
                + (item === divided ? Self.ruleRoom : 0)
        }
    }

    var width: CGFloat { zones.reduce(0, +) }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = TimerBar.height / 2
            // It gives under the press as the glass buttons do, which takes
            // the buttons standing inside it.
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.wantsLayer = true
            effect.layer?.cornerRadius = TimerBar.height / 2
            effect.layer?.cornerCurve = .continuous
            surface = effect
        }
        super.init(frame: frame)
        rule.boxType = .separator
        buttons.wantsLayer = true
        addSubview(surface)
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.contentView = buttons
        } else {
            addSubview(buttons)
        }
        buttons.addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        surface.frame = bounds
        buttons.frame = bounds
        Glide.alpha(rule, to: divided == nil ? 0 : 1)
        // Centred, so that a changing width opens both ways.
        var x = ((bounds.width - width) / 2).rounded()
        for (index, item) in items.enumerated() {
            let zone = zones[index]
            item.frame = NSRect(x: x, y: 0, width: zone, height: bounds.height)
            item.face = NSRect(
                x: index == 0 ? Self.inset
                    : items[index - 1] === item.partner ? Self.split : 0,
                y: Self.inset,
                width: item.width, height: bounds.height - 2 * Self.inset
            )
            if item === divided {
                rule.frame = NSRect(x: x + zone - Self.ruleRoom / 2 - 0.5, y: 10, width: 1, height: bounds.height - 20)
            }
            x += zone
        }
    }
}

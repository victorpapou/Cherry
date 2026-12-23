import AppKit
import QuartzCore
import SwiftUI
import YattFFIBindings
import YattUI

/// The timer in the footer's right corner. The stopwatch and the pomodoro
/// are two modes apart (owner 2026-12-12, as in v1): at rest each is a glass
/// button of its own (owner 2026-12-20), while one mode goes only its
/// controls stay, in one island.
final class TimerBar: NSView, PointerZones {
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkip: (() -> Void)?
    /// The chevron: the durations menu, anchored to the view given.
    var onMenu: ((NSView) -> Void)?

    static let height: CGFloat = 36
    /// A segment's hover fill inside an island, the tomato's.
    static let segment = NSSize(width: height - 8, height: height - 2 * GlassIsland.inset)

    private let island = GlassIsland()
    /// The stopwatch apart from the pomodoro, at rest: an island of its own.
    private let side = GlassIsland()
    private static let gap = Layout.buttonGap
    /// A change of mode under way (owner 2026-12-20): the island that stays
    /// grows out of the button clicked, the other one only fades.
    private var morph: (grower: GlassIsland, from: NSRect)?
    var isMorphing: Bool { morph != nil }
    private var runningMode: Mode?

    private let start = CapsuleButton()
    private let tomato = CapsuleButton()
    private let chevron = CapsuleButton()
    private let skip = CapsuleButton()
    private let stop = CapsuleButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(island)
        addSubview(side)
        chevron.run = { [weak self] in
            guard let self else { return }
            onMenu?(chevron)
        }
        skip.run = { [weak self] in self?.onSkip?() }
        stop.run = { [weak self] in self?.onStop?() }
        chevron.set(symbol: "chevron.down", title: nil, tip: L10n.TimerBar.durations, size: 9)
        chevron.fixedWidth = 18
        chevron.padding.right = 2
        chevron.tint = Palette.textSecondary
        skip.set(symbol: "forward.end.fill", title: nil, tip: L10n.TimerBar.skipBreak)
        stop.set(symbol: "stop.fill", title: nil, tip: L10n.TimerBar.stop)
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // Over a text column the I-beam would show through.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? { .arrow }

    func show(_ state: TimerState?) {
        let wasApart = !side.items.isEmpty
        let was = (side: side.frame, island: island.frame, mode: runningMode)
        runningMode = state.flatMap { $0.phase == .idle ? nil : $0.mode }
        if let state, state.phase != .idle {
            let isPomodoro = state.mode == .pomodoro
            let onBreak = isPomodoro && state.phase != .work
            let time = formatClock(isPomodoro ? state.remainingMs ?? 0 : state.elapsedMs)
            let tip = state.isRunning ? L10n.Common.pause : L10n.Common.resume
            // The button that started the mode becomes its clock. A pomodoro
            // shows no play or pause: its words dim while it waits.
            let clock = isPomodoro ? tomato : start
            if isPomodoro {
                tomato.fixedWidth = nil
                tomato.padding.left = 0
                tomato.run = { [weak self] in self?.onPlay?() }
                tomato.set(
                    symbol: nil, title: onBreak ? L10n.TimerBar.breakLabel(time) : time,
                    tip: tip, size: 16, kind: onBreak ? "break" : "pomodoro",
                    dim: !state.isRunning, logo: !onBreak
                )
            } else {
                start.run = { [weak self] in self?.onPlay?() }
                start.set(symbol: state.isRunning ? "pause.fill" : "play.fill", title: time, tip: tip, kind: "stopwatch")
            }
            tomato.join(nil)
            chevron.join(nil)
            // No chevron: a cycle under way is not to be set up.
            side.items = []
            island.items = [clock] + (onBreak ? [skip] : []) + [stop]
        } else {
            start.run = { [weak self] in self?.onPlay?() }
            start.set(symbol: "play.fill", title: nil, tip: L10n.TimerBar.stopwatch)
            tomato.run = { [weak self] in self?.onPomodoro?() }
            tomato.fixedWidth = TimerBar.segment.width
            tomato.padding.left = 2
            tomato.set(symbol: nil, title: nil, tip: L10n.TimerBar.pomodoro, size: 18, kind: "tomato", logo: true)
            // One button to the eye, two to the click (owner 2026-12-12).
            tomato.join(chevron)
            chevron.join(tomato)
            // The stopwatch leaves the island before the other takes it.
            island.items = [tomato, chevron]
            side.items = [start]
        }
        settle(wasApart: wasApart, was: was)
        needsLayout = true
        superview?.needsLayout = true
    }

    /// Sets up the way from the islands of a moment ago to the new ones.
    private func settle(wasApart: Bool, was: (side: NSRect, island: NSRect, mode: Mode?)) {
        let apart = !side.items.isEmpty
        if apart { side.isHidden = false }
        let calm = window == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard wasApart != apart, !calm else {
            if wasApart != apart || calm {
                side.alphaValue = 1
                island.alphaValue = 1
                side.isHidden = !apart
            }
            return
        }
        let stopwatch = (runningMode ?? was.mode) == .stopwatch
        let grower = !apart ? island : stopwatch ? side : island
        // Starting: out of the button clicked. Stopping: back into it.
        let source = !apart && stopwatch ? was.side : was.island
        morph = (grower, source.offsetBy(dx: frame.minX, dy: frame.minY))
        addSubview(grower, positioned: .above, relativeTo: nil)
        Glide.alpha(grower, to: 1, law: Motion.faster.eased)
        let other = grower === side ? island : side
        if apart {
            other.alphaValue = 0
            Glide.alpha(other, to: 1, law: Motion.slow.eased)
        } else if stopwatch {
            // The island starts where the other stood: nothing left to fade.
            other.alphaValue = 0
            other.isHidden = true
        } else {
            Glide.alpha(other, to: 0, law: Motion.fast.eased) { [weak self] in
                guard let self, side.items.isEmpty else { return }
                side.isHidden = true
            }
        }
    }

    /// The chevron points back while its menu is open.
    var menuOpen = false {
        didSet { chevron.turn(menuOpen) }
    }

    /// The width the content asks for.
    var fittingWidth: CGFloat {
        island.width + (side.items.isEmpty ? 0 : side.width + Self.gap)
    }

    /// The button that starts the stopwatch, in the superview's space.
    var playFrame: NSRect {
        let part = side.items.isEmpty ? island.frame : side.frame
        return part.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    override func layout() {
        super.layout()
        let apart = !side.items.isEmpty
        let left = apart ? side.width + Self.gap : 0
        let places = [
            (island, NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)),
            // An emptied island fades where it stood, at its own size.
            (side, apart ? NSRect(x: 0, y: 0, width: side.width, height: bounds.height) : nil),
        ]
        // Not before the board has given the bar its new place.
        if let morph, abs(bounds.width - fittingWidth) < 0.5,
           let to = places.first(where: { $0.0 === morph.grower })?.1 {
            self.morph = nil
            let from = morph.from.offsetBy(dx: -frame.minX, dy: -frame.minY)
            morph.grower.frame = NSRect(x: from.minX, y: 0, width: from.width, height: bounds.height)
            Glide.span(morph.grower, x: to.minX, width: to.width, spring: Motion.slow.eased)
        }
        for (view, place) in places {
            if let place, !Glide.isMoving(view) { view.frame = place }
        }
        side.needsLayout = true
        island.needsLayout = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    // Between the two buttons is the column, not the timer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let x = convert(point, from: superview).x
        let between = !side.items.isEmpty && x >= side.frame.maxX && x < island.frame.minX
        return between ? nil : super.hitTest(point)
    }
}

/// A button of its own: the whole tile takes the click, the hover fill stands
/// 4 pt inside the island (owner 2026-12-12).
final class CapsuleButton: HoverView {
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
        didSet { model.tint = tint }
    }
    /// Where the fill and the glyph go inside the zone.
    var face = NSRect.zero {
        didSet { needsLayout = true }
    }

    private(set) weak var partner: CapsuleButton?
    private let fill = FillView()
    private let model = PillModel()
    private lazy var content: NSHostingView<PillFace> = {
        let view = PillHost(rootView: PillFace(model: model))
        view.sizingOptions = []
        // Near a title bar the glyph sank by its safe area.
        view.safeAreaRegions = []
        return view
    }()
    override func hoverChanged() { paint(); partner?.paint(); onHover?() }
    override func pressChanged() { paint() }
    override func clicked(_ event: NSEvent) { run?() }

    /// Shares one fill with `other`, each rounded on its outer side only.
    func join(_ other: CapsuleButton?) {
        partner = other
        needsLayout = true
        paint()
    }

    /// Where the pointer is now: a button that moved, left or came back gets
    /// no exit event of its own.
    func refreshHover() {
        // During a press the pointer may deliberately leave the tile while
        // the glass is pulled sideways; the hold itself decides when the
        // hover ends, not the button's changing geometry.
        guard !pressed else { return }
        var over = false
        if !leaving, NSApp.isActive, let window, superview != nil {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            over = window.isVisible && bounds.contains(point)
        }
        if over != hovered { hovered = over }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill.alphaValue = 0
        [fill, content].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(
        symbol: String?, title: String?, tip: String, size: CGFloat = 12,
        kind: String = "", dim: Bool = false, logo: Bool = false
    ) {
        let calm = window == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(calm ? nil : .spring(Motion.normal.eased)) {
            model.size = size
            model.symbol = symbol
            model.title = title ?? ""
            model.kind = kind
            model.tint = tint
            model.dim = dim
            model.logo = logo
        }
        toolTip = tip
        setAccessibilityLabel(tip)
        needsLayout = true
    }

    /// Turns the glyph round, or back.
    func turn(_ over: Bool) {
        withAnimation(.spring(Motion.normal.eased)) { model.angle = over ? 180 : 0 }
    }

    private var iconWidth: CGFloat {
        if model.logo { return model.size }
        let look = NSImage.SymbolConfiguration(pointSize: model.size, weight: .semibold)
        let image = model.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return image?.withSymbolConfiguration(look).map { ceil($0.size.width) } ?? 0
    }
    private var labelWidth: CGFloat {
        guard !model.title.isEmpty else { return 0 }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        return ceil((model.title as NSString).size(withAttributes: [.font: font]).width) + 4
    }
    private var between: CGFloat { iconWidth > 0 && labelWidth > 0 ? 3 : 0 }

    var width: CGFloat { fixedWidth ?? max(28, iconWidth + between + labelWidth + 16) }

    override func layout() {
        super.layout()
        fill.frame = face
        fill.inner = partner.map { $0.frame.minX > frame.minX ? .right : .left }
        content.frame = face.offsetBy(dx: (padding.left - padding.right) / 2, dy: 0)
        refreshHover()
    }

    fileprivate func paint() {
        let shared: CGFloat = partner?.hovered == true ? 0.6 : 0
        // The same fade as the glass buttons' ink; the press is the glass's.
        fill.pressed = pressed
        HoverShade.fade(fill, pressed || hovered ? 1 : shared)
    }

    // The tile is one target: its picture and text are not.
    override func hitTest(_ point: NSPoint) -> NSView? { !leaving && frame.contains(point) ? self : nil }
    override var mouseDownCanMoveWindow: Bool { false }
    // A click counts while the durations menu holds the keyboard: HoverView
    // takes the first mouse.

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHover()
    }

    override func accessibilityPerformPress() -> Bool {
        run?()
        return true
    }
}

/// The face takes the glass's vibrancy as the image view of a `GlassButton`
/// does; a hosting view declines it by default. The cherry keeps its colours.
private final class PillHost: NSHostingView<PillFace> {
    override var allowsVibrancy: Bool { !rootView.model.logo }
}

/// The hover fill: round, but for the corners that face the other half of a
/// split button (owner's reference 2026-12-12).
final class FillView: NSView {
    enum Side { case left, right }
    var inner: Side? {
        didSet { needsDisplay = true }
    }
    var pressed = false {
        didSet { needsDisplay = true }
    }

    override func viewDidMoveToWindow() { HoverBurn.blend(self) }
    override func viewDidChangeEffectiveAppearance() { HoverBurn.blend(self) }

    override func draw(_ dirtyRect: NSRect) {
        let outer = bounds.height / 2
        let left = inner == .left ? GlassIsland.seam : outer
        let right = inner == .right ? GlassIsland.seam : outer
        let path = NSBezierPath.smooth(bounds, left: left, right: right)
        HoverBurn.color(for: self, pressed: pressed).setFill()
        path.fill()
    }
}

/// A hairline between two buttons; the system separator is lost on glass.
private final class RuleView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.16).setFill()
        bounds.fill()
    }
}

/// One glass island holding buttons side by side, the buttons inside the
/// glass so that it answers their press.
final class GlassIsland: NSView {
    /// Halves with no line between them, as back and forward.
    var ruleless = false
    static let inset: CGFloat = 4
    private static let ruleRoom: CGFloat = 5
    static let split: CGFloat = 3
    /// The corners a joined pair turns to its seam, in the footer and in the
    /// task head alike.
    static let seam: CGFloat = 4
    private let surface: NSView
    private let buttons = NSView()
    private var rules: [RuleView] = []

    var items: [CapsuleButton] = [] {
        didSet {
            // The clock shows every second: a button put back under the
            // mouse would lose its click.
            guard items != oldValue else { return }
            let moving = window != nil && !oldValue.isEmpty
            if moving {
                for item in oldValue where items.contains(item) {
                    places[ObjectIdentifier(item)] = item.frame.midX - bounds.width / 2
                }
                // The rules come back once the buttons are on their way.
                rules.forEach { $0.alphaValue = 0 }
            }
            // Those that leave melt where they stood, those that come appear.
            for item in oldValue where !items.contains(item) {
                item.leaving = true
                item.refreshHover()
                guard moving else {
                    item.removeFromSuperview()
                    continue
                }
                PillMotion.pop(item, out: true)
                Glide.alpha(item, to: 0, law: PillMotion.swap) { [weak item] in
                    guard let item, item.leaving else { return }
                    PillMotion.settle(item)
                    item.removeFromSuperview()
                }
            }
            for item in items {
                let fresh = item.superview == nil || item.leaving
                item.leaving = false
                PillMotion.settle(item)
                buttons.addSubview(item)
                item.onHover = { [weak self] in self?.fadeRule() }
                if fresh, moving {
                    if !Glide.isMoving(item) { item.alphaValue = 0 }
                    Glide.alpha(item, to: 1, law: PillMotion.swap)
                    // After layout has given it a frame to grow in.
                    DispatchQueue.main.async { [weak item] in
                        if let item, !item.leaving { PillMotion.pop(item, out: false) }
                    }
                } else if fresh {
                    // It may still be fading out of the other island: a
                    // bare alpha would be written over (owner 2026-12-20,
                    // play gone after a start and a stop).
                    Glide.alpha(item, to: 1, law: PillMotion.swap)
                } else {
                    item.alphaValue = 1
                }
            }
            needsLayout = true
        }
    }

    /// Whether a rule stands after the button at `index`: between any two
    /// that are not halves of one.
    private func ruled(_ index: Int) -> Bool {
        !ruleless && index + 1 < items.count && items[index + 1] !== items[index].partner
    }

    /// The buttons either side of each rule.
    private var ruledPairs: [(CapsuleButton, CapsuleButton)] {
        items.indices.filter(ruled).map { (items[$0], items[$0 + 1]) }
    }

    /// A rule gives way to a fill that comes up beside it.
    private func fadeRule() {
        for (rule, pair) in zip(rules, ruledPairs) {
            // No rule beside a fill, however the fill got there.
            let near = pair.0.isHovered || pair.1.isHovered
            Glide.alpha(rule, to: near ? 0 : 1, law: Motion.faster.eased)
        }
    }

    /// The room each button's zone takes, the margins and the rule in it.
    private var zones: [CGFloat] {
        items.enumerated().map { index, item in
            item.width
                + (index > 0 && items[index - 1] === item.partner ? Self.split : 0)
                + (index == 0 ? Self.inset : 0)
                + (index == items.count - 1 ? Self.inset : 0)
                + (ruled(index) ? Self.ruleRoom : 0)
        }
    }

    var width: CGFloat { zones.reduce(0, +) }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = TimerBar.height / 2
            // It gives under the press as the glass buttons do, which takes
            // the buttons standing inside it.
            ButtonGlass.dress(glass)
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
        FooterSlot.views.add(self)
        buttons.wantsLayer = true
        addSubview(surface)
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.contentView = buttons
        } else {
            addSubview(buttons)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        surface.frame = bounds
        buttons.frame = bounds
        let wanted = ruledPairs.count
        while rules.count < wanted {
            let rule = RuleView()
            rule.alphaValue = window == nil ? 1 : 0
            buttons.addSubview(rule)
            rules.append(rule)
        }
        for (index, rule) in rules.enumerated() where index >= wanted {
            Glide.alpha(rule, to: 0, law: Motion.faster.eased)
        }
        var drawn = 0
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
            if ruled(index) {
                let rule = rules[drawn]
                drawn += 1
                rule.frame = NSRect(x: x + zone - Self.ruleRoom / 2 - 0.5, y: 10, width: 1, height: bounds.height - 20)
            }
            x += zone
        }
        fadeRule()
        travel()
    }

    /// Where the buttons stood about the island's middle before they changed.
    private var places: [ObjectIdentifier: CGFloat] = [:]

    private func travel() {
        guard !places.isEmpty else { return }
        for item in items {
            if let was = places[ObjectIdentifier(item)] {
                PillMotion.slide(item, from: was - (item.frame.midX - bounds.width / 2))
            }
        }
        places = [:]
    }
}

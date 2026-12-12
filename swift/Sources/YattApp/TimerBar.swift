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
        for (button, action) in [
            (start, #selector(tapPlay)), (tomato, #selector(tapPomodoro)), (chevron, #selector(tapMenu)),
            (clock, #selector(tapPlay)), (skip, #selector(tapSkip)), (stop, #selector(tapStop)),
        ] {
            button.target = self
            button.action = action
        }
        start.set(symbol: "play.fill", title: nil, tip: "Секундомер")
        tomato.set(symbol: nil, title: SymbolName.tomato, tip: "Помидор")
        chevron.set(symbol: "chevron.down", title: nil, tip: "Длительности", size: 10)
        chevron.reach = 4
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
            island.items = [clock] + (onBreak ? [skip] : []) + [stop] + (isPomodoro ? [chevron] : [])
        } else {
            island.divided = start
            island.items = [start, tomato, chevron]
        }
        needsLayout = true
        superview?.needsLayout = true
    }

    /// The width the content asks for.
    var fittingWidth: CGFloat { island.width }

    override func layout() {
        super.layout()
        island.frame = bounds
        island.needsLayout = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func tapPlay() { onPlay?() }
    @objc private func tapPomodoro() { onPomodoro?() }
    @objc private func tapStop() { onStop?() }
    @objc private func tapSkip() { onSkip?() }
    @objc private func tapMenu() { onMenu?(chevron) }
}

private final class CapsuleButton: NSButton {
    private var iconOnly = false
    /// Extra room the zone of a narrow glyph takes, to be easy to hit.
    var reach: CGFloat = 0

    convenience init() {
        self.init(title: "", target: nil, action: nil)
        // The system's own button that shows its bezel under the mouse.
        bezelStyle = .accessoryBarAction
        showsBorderOnlyWhileMouseInside = true
        controlSize = .large
        if #available(macOS 26.0, *) { borderShape = .capsule }
        imageHugsTitle = true
        contentTintColor = Palette.textPrimary
    }

    /// A click on a window that is not key counts too (the durations menu
    /// holds the keyboard while it is open).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(symbol: String?, title: String?, tip: String, size: CGFloat = 12) {
        image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
        }
        iconOnly = symbol != nil && title == nil
        imagePosition = title == nil ? .imageOnly : (image == nil ? .noImage : .imageLeading)
        attributedTitle = NSAttributedString(
            string: title.map { (image == nil ? "" : " ") + $0 } ?? "",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: Palette.textPrimary,
            ]
        )
        toolTip = tip
        setAccessibilityLabel(tip)
    }

    var width: CGFloat {
        (iconOnly ? 30 : ceil(attributedTitle.size().width) + (image == nil ? 14 : 34)) + reach
    }
}

/// One glass capsule holding buttons side by side.
private final class Capsule: NSView {
    private static let padding: CGFloat = 8
    private let surface: NSView
    private let content = NSView()

    private let rule = NSBox()
    /// A rule stands after this button.
    var divided: CapsuleButton?
    private static let ruleRoom: CGFloat = 9

    var items: [CapsuleButton] = [] {
        didSet {
            // The clock shows every second: a button put back under the
            // mouse would lose its click.
            guard items != oldValue else { return }
            oldValue.filter { $0.superview === content }.forEach { $0.removeFromSuperview() }
            items.forEach { content.addSubview($0) }
            content.addSubview(rule)
            needsLayout = true
        }
    }

    var width: CGFloat {
        items.reduce(Self.padding * 2 + (divided == nil ? 0 : Self.ruleRoom)) { $0 + $1.width }
    }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = TimerBar.height / 2
            glass.contentView = content
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.wantsLayer = true
            effect.layer?.cornerRadius = TimerBar.height / 2
            effect.addSubview(content)
            surface = effect
        }
        super.init(frame: frame)
        rule.boxType = .separator
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        rule.isHidden = divided == nil
        var x = Self.padding
        for (index, item) in items.enumerated() {
            // The end buttons take the padding too: the zone runs to the edge.
            let left = index == 0 ? Self.padding : 0
            let right = index == items.count - 1 ? Self.padding : 0
            item.frame = NSRect(x: x - left, y: 0, width: item.width + left + right, height: bounds.height)
            x += item.width
            if item === divided {
                rule.frame = NSRect(x: x + 4, y: 10, width: 1, height: bounds.height - 20)
                x += Self.ruleRoom
            }
        }
    }
}

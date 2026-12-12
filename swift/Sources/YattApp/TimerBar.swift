import AppKit
import YattFFIBindings
import YattUI

/// The timer in the footer. The stopwatch and the pomodoro are two modes
/// apart (owner 2026-12-12, as in v1): at rest each has its own glass
/// capsule, while one of them goes only its capsule stays.
final class TimerBar: NSView {
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkip: (() -> Void)?
    /// The chevron: the durations menu, anchored to the view given.
    var onMenu: ((NSView) -> Void)?

    static let height: CGFloat = 36
    private static let gap: CGFloat = 8

    private let stopwatch = Capsule()
    private let pomodoro = Capsule()

    private let start = CapsuleButton()
    private let tomato = CapsuleButton()
    private let chevron = CapsuleButton()
    /// The mode that goes: pause or resume with its clock, skip, stop.
    private let clock = CapsuleButton()
    private let skip = CapsuleButton()
    private let stop = CapsuleButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(stopwatch)
        addSubview(pomodoro)
        for (button, action) in [
            (start, #selector(tapPlay)), (tomato, #selector(tapPomodoro)), (chevron, #selector(tapMenu)),
            (clock, #selector(tapPlay)), (skip, #selector(tapSkip)), (stop, #selector(tapStop)),
        ] {
            button.target = self
            button.action = action
        }
        start.set(symbol: "play.fill", title: "Таймер", tip: "Секундомер")
        tomato.set(symbol: nil, title: "\(SymbolName.tomato) Помидор", tip: "Помидор")
        chevron.set(symbol: "chevron.down", title: nil, tip: "Длительности", size: 9)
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
            stopwatch.items = [clock] + (onBreak ? [skip] : []) + [stop] + (isPomodoro ? [chevron] : [])
            pomodoro.items = []
        } else {
            stopwatch.items = [start]
            pomodoro.items = [tomato, chevron]
        }
        needsLayout = true
        superview?.needsLayout = true
    }

    /// The width the content asks for.
    var fittingWidth: CGFloat {
        let widths = [stopwatch.width, pomodoro.width].filter { $0 > 0 }
        return widths.reduce(0, +) + Self.gap * CGFloat(widths.count - 1)
    }

    override func layout() {
        super.layout()
        var x = (bounds.width - fittingWidth) / 2
        for capsule in [stopwatch, pomodoro] {
            capsule.isHidden = capsule.items.isEmpty
            guard !capsule.isHidden else { continue }
            capsule.frame = NSRect(x: x, y: 0, width: capsule.width, height: bounds.height)
            capsule.needsLayout = true
            x += capsule.width + Self.gap
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func tapPlay() { onPlay?() }
    @objc private func tapPomodoro() { onPomodoro?() }
    @objc private func tapStop() { onStop?() }
    @objc private func tapSkip() { onSkip?() }
    @objc private func tapMenu() { onMenu?(chevron) }
}

private final class CapsuleButton: NSButton {
    convenience init() {
        self.init(title: "", target: nil, action: nil)
        isBordered = false
        imageHugsTitle = true
        contentTintColor = Palette.textPrimary
    }

    func set(symbol: String?, title: String?, tip: String, size: CGFloat = 12) {
        image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
        }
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
        imagePosition == .imageOnly ? 28 : ceil(fittingSize.width) + 12
    }
}

/// One glass capsule holding buttons side by side.
private final class Capsule: NSView {
    private static let padding: CGFloat = 8
    private let surface: NSView
    private let content = NSView()

    var items: [CapsuleButton] = [] {
        didSet {
            oldValue.filter { $0.superview === content }.forEach { $0.removeFromSuperview() }
            items.forEach { content.addSubview($0) }
            needsLayout = true
        }
    }

    var width: CGFloat {
        items.isEmpty ? 0 : items.reduce(Self.padding * 2) { $0 + $1.width }
    }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = TimerBar.height / 2
            glass.contentView = content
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
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        var x = Self.padding
        for item in items {
            item.frame = NSRect(x: x, y: 0, width: item.width, height: bounds.height)
            x += item.width
        }
    }
}

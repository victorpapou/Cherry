import AppKit
import YattFFIBindings
import YattUI

/// The timer at the bottom of a column that has it (owner 2026-12-12,
/// variant 6): one glass capsule, «▶ Начать | 🍅 ⌄».
final class ColumnTimerBar: NSView {
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    /// The chevron: the durations menu, anchored to the view given.
    var onMenu: ((NSView) -> Void)?

    static let height: CGFloat = 36

    private let surface: NSView
    private let content = NSView()
    private let play = NSButton()
    private let tomato = NSButton()
    private let chevron = NSButton()
    private let rule = NSBox()

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.height / 2
            glass.contentView = content
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.wantsLayer = true
            effect.layer?.cornerRadius = Self.height / 2
            effect.addSubview(content)
            surface = effect
        }
        super.init(frame: frame)
        addSubview(surface)
        rule.boxType = .separator
        content.addSubview(rule)
        for (button, action) in [
            (play, #selector(tapPlay)), (tomato, #selector(tapPomodoro)), (chevron, #selector(tapMenu)),
        ] {
            button.isBordered = false
            button.target = self
            button.action = action
            button.contentTintColor = Palette.textPrimary
            content.addSubview(button)
        }
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Длительности")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        chevron.toolTip = "Длительности"
        show(nil, active: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// `active` — this column is the one counted; the others stand ready and
    /// dim while the time goes elsewhere.
    func show(_ state: TimerState?, active: Bool) {
        let mine = active && state.map { $0.phase != .idle } == true ? state : nil
        let running = mine?.isRunning == true
        let pomodoro = running && mine?.mode == .pomodoro
        let title = mine.flatMap { TimerLook($0).label } ?? Strings.appTitle
        play.image = NSImage(systemSymbolName: running ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        play.imagePosition = .imageLeading
        play.imageHugsTitle = true
        play.attributedTitle = NSAttributedString(string: " " + title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: Palette.textPrimary,
        ])
        play.toolTip = running ? "Пауза" : (mine == nil ? "Секундомер" : "Продолжить")
        if pomodoro {
            tomato.title = ""
            tomato.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Стоп")
            tomato.toolTip = "Стоп"
        } else {
            tomato.image = nil
            tomato.title = SymbolName.tomato
            tomato.toolTip = "Помидор"
        }
        alphaValue = !active && state?.isRunning == true ? 0.5 : 1
        superview?.needsLayout = true
        needsLayout = true
    }

    /// The width the content asks for.
    var fittingWidth: CGFloat { ceil(play.fittingSize.width) + 14 + 13 + 22 + 18 + 12 }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        let playWidth = ceil(play.fittingSize.width) + 14
        play.frame = NSRect(x: 4, y: 0, width: playWidth, height: bounds.height)
        rule.frame = NSRect(x: play.frame.maxX + 6, y: 10, width: 1, height: bounds.height - 20)
        tomato.frame = NSRect(x: rule.frame.maxX + 6, y: 0, width: 22, height: bounds.height)
        chevron.frame = NSRect(x: tomato.frame.maxX, y: 0, width: 18, height: bounds.height)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func tapPlay() { onPlay?() }
    @objc private func tapPomodoro() { onPomodoro?() }
    @objc private func tapMenu() { onMenu?(chevron) }
}

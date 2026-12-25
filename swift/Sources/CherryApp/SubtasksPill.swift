import AppKit
import CherryUI

/// Whether a page shows its subtasks folded, the same for every task. The
/// side pane and each note window hold their own (owner 2026-12-23); the key
/// keeps it across launches.
@MainActor
enum SubtasksFold {
    static let key = "cherry.subtasksFolded"
    static let windowKey = "cherry.subtasksFolded.window"
    /// The side pane's.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// «Подзадачи 2/3», one button in two places (owner 2026-12-22): unfolded it
/// is the list's heading on the page; folded, a glass button at the pane's
/// foot, level with the timer's, where a sign stands for the words.
// DESIGN-TODO: the folded pill is not in Sketch.
final class SubtasksPill: PressHoldButton {
    static let height = TimerBar.height
    /// From the pill's edge to its words.
    static let pad: CGFloat = 14
    private static let gap: CGFloat = 6
    private static let turn: CGFloat = 14

    var press: (() -> Void)?

    private let plate: NSView
    private let shade = HoverShade()
    private let label = NSTextField(labelWithString: L10n.Column.subtasks)
    private let sign = NSImageView()
    private let count = NSTextField(labelWithString: "")
    private let chevron = NSImageView()

    /// 1 is the button at the foot, 0 the heading on the page. On the way the
    /// words roll up into the sign.
    var lift: CGFloat = 0 {
        didSet {
            plate.alphaValue = min(max(lift, 0), 1)
            plate.isHidden = lift <= 0.001
            guard lift != oldValue else { return }
            needsLayout = true
        }
    }

    init() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            ButtonGlass.dress(glass)
            glass.cornerRadius = Self.height / 2
            plate = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.wantsLayer = true
            effect.layer?.cornerRadius = Self.height / 2
            effect.layer?.cornerCurve = .continuous
            plate = effect
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: Self.height))
        FooterSlot.views.add(self)
        title = ""
        isBordered = false
        wantsLayer = true
        target = self
        action = #selector(pressed)
        label.font = .systemFont(ofSize: Typography.detailTaskSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byClipping
        count.font = .monospacedDigitSystemFont(ofSize: Typography.detailTaskSize, weight: .regular)
        count.textColor = Palette.textSecondary
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        chevron.contentTintColor = Palette.textSecondary
        sign.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Typography.detailTaskSize, weight: .medium))
        sign.contentTintColor = Palette.headerGlyph
        sign.alphaValue = 0
        shade.shows = { [weak self] in self?.lift ?? 0 > 0.5 }
        shade.pressing = { [weak self] in self?.isHighlighted == true }
        for view in [plate, shade, label, sign, count, chevron] { addSubview(view) }
        onEndPress = { [weak self] _ in self?.shade.paint() }
        setAccessibilityLabel(L10n.Column.subtasks)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { press?() }

    func show(done: Int, all: Int, folded: Bool) {
        // One subtask is plain to see (owner 2026-12-22).
        count.stringValue = all > 1 ? "\(done)/\(all)" : ""
        toolTip = folded ? L10n.Column.unfoldSubtasks : L10n.Column.foldSubtasks
        setAccessibilityValue(count.stringValue)
        needsLayout = true
    }

    private var numbers: CGFloat { count.stringValue.isEmpty ? 0 : ceil(count.fittingSize.width) }

    /// The heading's width, the button's, or one on the way between them.
    func width(lift: CGFloat) -> CGFloat {
        let after = numbers > 0 ? Self.gap + numbers : 0
        let open = Self.pad * 2 + ceil(label.fittingSize.width) + after + Self.gap + Self.turn
        // Alone the sign makes a circle, as the timer's play does.
        let shut = numbers > 0 ? Self.pad * 2 + ceil(sign.fittingSize.width) + after : Self.height
        return max(open + (shut - open) * lift, Self.height)
    }

    override func layout() {
        super.layout()
        plate.frame = bounds
        shade.frame = bounds
        let part = min(max(lift, 0), 1)
        func put(_ view: NSView, x: CGFloat, width: CGFloat, size: NSSize) {
            view.frame = NSRect(
                x: x, y: ((bounds.height - size.height) / 2).rounded(), width: width, height: size.height
            )
        }
        let mark = sign.fittingSize, words = label.fittingSize
        let edge = numbers > 0 ? Self.pad : (Self.height - ceil(mark.width)) / 2
        // The label's own two points of margin aside.
        let start = Self.pad - 2
        put(sign, x: start + (edge - start) * part, width: ceil(mark.width), size: mark)
        sign.alphaValue = max(0, part * 2 - 1)
        // Rolled up from its end toward the sign, gone before the sign is in.
        put(label, x: start, width: ceil(words.width) * (1 - part), size: words)
        label.alphaValue = max(0, 1 - part * 2)
        let from = start + ceil(words.width), to = edge + ceil(mark.width)
        var x = from + (to - from) * part + Self.gap
        if numbers > 0 {
            put(count, x: x, width: numbers, size: count.fittingSize)
            x += numbers + Self.gap
        }
        put(chevron, x: x, width: Self.turn, size: NSSize(width: Self.turn, height: Self.turn))
        chevron.alphaValue = max(0, 1 - part * 2)
    }

    /// The whole pill takes the click; on the page only its line does, clear
    /// of the row below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let host = superview else { return nil }
        let zone = lift > 0.5 ? bounds : bounds.insetBy(dx: 0, dy: (Self.height - Typography.taskLineHeight) / 2)
        return zone.contains(convert(point, from: host)) ? self : nil
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

extension SubtasksPill: PointerZones {
    /// Over the page's text the I-beam would show through.
    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? { .arrow }
}

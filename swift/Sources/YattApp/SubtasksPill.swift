import AppKit
import YattUI

/// Whether pages show their subtasks folded, the same for every task.
@MainActor
enum SubtasksFold {
    static let key = "cherry.subtasksFolded"
    static let changed = Notification.Name("CherrySubtasksFolded")
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// «Подзадачи 2/3», one button in two places (owner 2026-12-22): folded it is
/// a glass pill at the pane's foot, level with the timer's buttons; unfolded
/// the same words lie on the page as the list's heading.
// DESIGN-TODO: the folded pill is not in Sketch.
final class SubtasksPill: PressHoldButton {
    static let height = TimerBar.height
    /// From the pill's edge to its words.
    static let pad: CGFloat = 14
    private static let gap: CGFloat = 6
    private static let turn: CGFloat = 14

    var press: (() -> Void)?

    private let plate: NSView
    private let shade = HoverShade(hoverPadding: 3)
    private let label = NSTextField(labelWithString: L10n.Column.subtasks)
    private let sign = NSImageView()
    private let count = NSTextField(labelWithString: "")
    private let chevron = NSImageView()

    /// 1 is the pill in the air, 0 the heading on the page.
    var lift: CGFloat = 0 {
        didSet {
            plate.alphaValue = min(max(lift, 0), 1)
            plate.isHidden = lift <= 0.001
            // Points where a click sends it: down onto the page's list, or up
            // out of the foot.
            chevron.frameCenterRotation = 180 * lift
        }
    }

    /// No room for the words beside the timer: a sign stands for them.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            label.isHidden = compact
            sign.isHidden = !compact
            needsLayout = true
        }
    }

    init() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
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
        title = ""
        isBordered = false
        wantsLayer = true
        target = self
        action = #selector(pressed)
        label.font = .systemFont(ofSize: Typography.detailTaskSize, weight: .semibold)
        label.textColor = Palette.textPrimary
        count.font = .monospacedDigitSystemFont(ofSize: Typography.detailTaskSize, weight: .regular)
        count.textColor = Palette.textSecondary
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        chevron.contentTintColor = Palette.textSecondary
        sign.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Typography.detailTaskSize, weight: .medium))
        sign.contentTintColor = Palette.textPrimary
        sign.isHidden = true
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
        count.stringValue = all > 0 ? "\(done)/\(all)" : ""
        toolTip = folded ? L10n.Column.unfoldSubtasks : L10n.Column.foldSubtasks
        setAccessibilityValue(count.stringValue)
        needsLayout = true
    }

    /// The width with the words, or with the sign alone.
    func width(compact: Bool) -> CGFloat {
        let head = compact ? ceil(sign.fittingSize.width) : ceil(label.fittingSize.width)
        let numbers = count.stringValue.isEmpty ? 0 : ceil(count.fittingSize.width) + Self.gap
        return Self.pad * 2 + head + numbers + Self.gap + Self.turn
    }

    var width: CGFloat { width(compact: compact) }

    override func layout() {
        super.layout()
        plate.frame = bounds
        shade.frame = bounds
        // The label's own two points of margin aside.
        var x = Self.pad - (compact ? 0 : 2)
        for view in [compact ? sign : label, count, chevron] as [NSView] {
            // Square, so that it turns without being cut.
            let size = view === chevron ? NSSize(width: Self.turn, height: Self.turn) : view.fittingSize
            if view === count, count.stringValue.isEmpty { continue }
            let rotation = view.frameCenterRotation
            view.frameCenterRotation = 0
            view.frame = NSRect(
                x: x, y: ((bounds.height - size.height) / 2).rounded(), width: ceil(size.width), height: size.height
            )
            view.frameCenterRotation = rotation
            x += ceil(size.width) + Self.gap
        }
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

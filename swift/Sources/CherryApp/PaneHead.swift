import AppKit
import CherryUI

/// Where the open task stands: its column, and its place among the tasks of
/// its own level there.
struct PanePlace: Equatable {
    var icon: String
    var column: String
    var index: Int
    var count: Int
}

/// The column's sign and name at the head of a page (owner 2026-12-22); it
/// gives way upward to the task's title once that has scrolled off.
final class PlaceLabel: NSView {
    /// A label too: a window behind dims its bar's labels and pictures apart,
    /// and the sign must stay one colour with the name.
    let icon = NSTextField(labelWithString: "")
    private let name = FadingLabel(labelWithString: "")
    /// «2/8» right after the name (owner 2026-12-22).
    let count = NSTextField(labelWithString: "")
    private let badge = CountBadge()
    private var middle: NSLayoutConstraint?
    private var shown = true
    static let side: CGFloat = 20
    /// Where it starts, in a note window's bar.
    var lead: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        icon.alignment = .center
        // The same weight and colour as the sign (owner 2026-12-22).
        name.font = .systemFont(ofSize: Typography.taskSize)
        name.textColor = Palette.textSecondary
        name.lineBreakMode = .byClipping
        name.maximumNumberOfLines = 1
        name.wantsLayer = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = Palette.textSecondary
        for view in [icon, name, badge, count] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let middle = icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        self.middle = middle
        NSLayoutConstraint.activate([
            middle,
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: PinnedCheck.margin + Self.side / 2),
            icon.widthAnchor.constraint(equalToConstant: Self.side + 8),
            // On the page's own line of words (see `Layout.paneTextStep`).
            name.leadingAnchor.constraint(
                equalTo: icon.centerXAnchor, constant: Layout.paneTextStep - Layout.checkboxSize / 2
            ),
            badge.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            count.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 7),
            badge.trailingAnchor.constraint(equalTo: count.trailingAnchor, constant: 7),
            badge.topAnchor.constraint(equalTo: count.topAnchor, constant: -2),
            badge.bottomAnchor.constraint(equalTo: count.bottomAnchor, constant: 2),
            count.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            name.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Words only: the bar under them drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ place: PanePlace?) {
        let sign = place.flatMap { NSImage(systemSymbolName: $0.icon, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: Typography.columnIconSymbolSize, weight: .regular))
        let attachment = NSTextAttachment()
        attachment.image = sign
        let text = NSMutableAttributedString(attachment: attachment)
        let middle = NSMutableParagraphStyle()
        middle.alignment = .center
        text.addAttributes([
            .foregroundColor: Palette.textSecondary, .font: NSFont.systemFont(ofSize: Typography.taskSize),
            .paragraphStyle: middle,
        ], range: NSRange(location: 0, length: text.length))
        icon.attributedStringValue = sign == nil ? NSAttributedString() : text
        name.stringValue = place?.column ?? ""
        // A task alone on its level has no neighbours to count.
        count.stringValue = place.flatMap { $0.count < 2 ? nil : "\($0.index + 1)/\($0.count)" } ?? ""
        badge.isHidden = count.stringValue.isEmpty
    }

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        Glide.alpha(self, to: on ? 1 : 0, law: Motion.fast.eased)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let middle else { return }
        Glide.value(
            self, "rise", from: middle.constant, to: on ? 0 : -8, law: PointSpring(spring: Motion.fast.eased)
        ) { [weak middle] in middle?.constant = $0 }
    }
}

/// The plate under a count, as the developer badge's in the settings.
private final class CountBadge: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}

/// Two chevrons: the neighbours on the open task's own level
/// (owner 2026-12-22, in place of the two-finger swipe).
final class PaneStepper: NSView {
    /// A half is narrowed from the seam's side only: its sign keeps the
    /// distance to the outer edge and stands nearer the other.
    static let side = Layout.titlebarItemSize - 4
    static let width = 2 * side + GlassIsland.split
    private static let lean: CGFloat = 2

    /// −1 is the task above, 1 the one below.
    var step: ((Int) -> Void)?
    let up = BareButton(symbol: "chevron.up", hoverPadding: 0, lean: PaneStepper.lean)
    let down = BareButton(symbol: "chevron.down", hoverPadding: 0, lean: -PaneStepper.lean)
    /// One ink in two halves, as the pomodoro's and its chevron's (owner
    /// 2026-12-23): no glass, the other half answers more faintly.
    private let upInk = FillView()
    private let downInk = FillView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        up.press = { [weak self] in self?.step?(-1) }
        down.press = { [weak self] in self?.step?(1) }
        for (button, tip) in [(up, L10n.Chrome.previousTask), (down, L10n.Chrome.nextTask)] {
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
        }
        upInk.inner = .right
        downInk.inner = .left
        for (button, ink) in [(up, upInk), (down, downInk)] {
            ink.alphaValue = 0
            addSubview(ink)
            button.dropShade()
            button.onInk = { [weak self] in self?.paintInk() }
        }
        for view in [up, down] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            up.leadingAnchor.constraint(equalTo: leadingAnchor),
            down.leadingAnchor.constraint(equalTo: up.trailingAnchor, constant: GlassIsland.split),
            down.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for button in [up, down] {
            button.widthAnchor.constraint(equalToConstant: Self.side).isActive = true
            button.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize).isActive = true
        }
        set(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // The footer's pair stands 3 apart.
        upInk.frame = up.frame
        downInk.frame = down.frame
    }

    private func paintInk() {
        for (button, ink, other) in [(up, upInk, down), (down, downInk, up)] {
            let own = button.over || button.isHighlighted
            let shared: CGFloat = other.isEnabled && (other.over || other.isHighlighted) ? 0.6 : 0
            ink.pressed = button.isHighlighted
            // A spent arrow answers only as its neighbour's other half.
            HoverShade.fade(ink, own && button.isEnabled ? 1 : shared)
        }
    }

    /// Its pane is shut: nothing to step through, whatever the count.
    private(set) var away = false
    private var alone = true

    func setAway(_ away: Bool, animated: Bool) {
        self.away = away
        dressPresence(animated: animated)
    }

    private func dressPresence(animated: Bool = true) {
        Presence.set(self, shown: !away && !alone, animated: animated)
    }

    func set(_ place: PanePlace?) {
        alone = place?.count ?? 0 < 2
        dressPresence()
        guard let place else { return }
        up.isEnabled = place.index > 0
        down.isEnabled = place.index + 1 < place.count
    }
}

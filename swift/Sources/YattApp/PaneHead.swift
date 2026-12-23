import AppKit
import YattUI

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
        count.font = .monospacedDigitSystemFont(ofSize: Typography.propSize, weight: .regular)
        count.textColor = Palette.textSecondary
        for view in [icon, name, count] as [NSView] {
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
            count.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
            count.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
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

/// The signs at the head of an open task, in one island (owner 2026-12-23):
/// the chevrons to the neighbours on its level, then the window's own buttons.
/// The footer's island and buttons, so the hover is the pomodoro's.
final class PaneIsland: NSView {
    /// All four buttons: two 4 pt margins, four of 28, the 3 pt between the
    /// chevrons and two rules of 5.
    static let width: CGFloat = 133

    /// −1 is the task above, 1 the one below.
    var step: ((Int) -> Void)?

    private let island = GlassIsland()
    private let up = CapsuleButton()
    private let down = CapsuleButton()
    private var extras: [CapsuleButton] = []
    private var steps = false
    private lazy var wide = widthAnchor.constraint(equalToConstant: 0)

    /// The buttons after the chevrons; `false` puts them away.
    var extrasShown = true {
        didSet { fill() }
    }

    init(_ buttons: [(symbol: String, tip: String, press: () -> Void)]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(island)
        up.set(symbol: "chevron.up", title: nil, tip: L10n.Chrome.previousTask)
        down.set(symbol: "chevron.down", title: nil, tip: L10n.Chrome.nextTask)
        up.run = { [weak self] in self?.step?(-1) }
        down.run = { [weak self] in self?.step?(1) }
        up.join(down)
        down.join(up)
        extras = buttons.map { item in
            let button = CapsuleButton()
            button.set(symbol: item.symbol, title: nil, tip: item.tip, size: 14)
            button.run = item.press
            return button
        }
        wide.isActive = true
        heightAnchor.constraint(equalToConstant: TimerBar.height).isActive = true
        fill()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func fill() {
        island.items = (steps ? [up, down] : []) + (extrasShown ? extras : [])
        isHidden = island.items.isEmpty
        wide.constant = island.width
        needsLayout = true
    }

    override func layout() {
        super.layout()
        island.frame = bounds
    }

    func set(_ place: PanePlace?) {
        steps = place?.count ?? 0 >= 2
        fill()
        guard let place else { return }
        up.isEnabled = place.index > 0
        down.isEnabled = place.index + 1 < place.count
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

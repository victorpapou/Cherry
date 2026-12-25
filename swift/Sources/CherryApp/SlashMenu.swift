import AppKit
import CherryUI

/// What «/» offers for the line under the caret.
enum SlashBlock: CaseIterable {
    case text, subheading, bullet, number, todo, divider, table

    var title: String {
        switch self {
        case .text: L10n.Slash.text
        case .subheading: L10n.Slash.subheading
        case .bullet: L10n.Slash.bullet
        case .number: L10n.Slash.number
        case .todo: L10n.Slash.todo
        case .divider: L10n.Slash.divider
        case .table: L10n.Slash.table
        }
    }

    /// English words that find it whatever the interface language.
    private var keywords: String {
        switch self {
        case .text: "text paragraph plain"
        case .subheading: "h2 heading subheading subtitle"
        case .bullet: "bulleted list"
        case .number: "numbered list"
        case .todo: "todo to-do checkbox task"
        case .divider: "divider line separator hr"
        case .table: "table"
        }
    }

    var symbol: String {
        switch self {
        case .text: "textformat"
        case .subheading: "textformat.size"
        case .bullet: "list.bullet"
        case .number: "list.number"
        case .todo: "checkmark.square"
        case .divider: "minus"
        case .table: "tablecells"
        }
    }

    static func matching(_ query: String) -> [SlashBlock] {
        let query = query.lowercased()
        guard !query.isEmpty else { return allCases }
        return allCases.filter { block in
            block.title.lowercased().contains(query)
                || block.keywords.split(separator: " ").contains { $0.hasPrefix(query) }
        }
    }
}

/// The «/» menu: the app's glass popover at the caret, driven from the text,
/// which keeps the keyboard. DESIGN-TODO: not in the mockup (rows, symbols,
/// sizes).
@MainActor
final class SlashMenu {
    static let width: CGFloat = 220
    static let rowHeight: CGFloat = 30
    static let padding: CGFloat = 6

    private let list = List(frame: .zero)
    private lazy var glass = GlassMenu(
        content: list, width: Self.width, height: height(SlashBlock.allCases.count)
    )

    private(set) var shown: [SlashBlock] = []
    private(set) var highlighted = 0
    var onPick: ((SlashBlock) -> Void)?
    var onClose: (() -> Void)?
    var isOpen: Bool { glass.isOpen }

    private func height(_ rows: Int) -> CGFloat { CGFloat(rows) * Self.rowHeight + Self.padding * 2 }

    /// `caret` is in screen coordinates.
    func open(at caret: NSRect, in window: NSWindow) {
        glass.takesKeys = false
        glass.onToggle = { [weak self] open in if !open { self?.onClose?() } }
        list.onPick = { [weak self] in self?.onPick?($0) }
        list.onHover = { [weak self] in self?.highlight($0) }
        show(SlashBlock.allCases)
        glass.open(at: caret, in: window)
    }

    func show(_ blocks: [SlashBlock]) {
        guard blocks != shown || list.subviews.isEmpty else { return }
        shown = blocks
        highlighted = 0
        let size = NSSize(width: Self.width, height: height(blocks.count))
        list.fill(blocks, height: size.height)
        list.light(highlighted)
        glass.resize(to: size)
    }

    func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        highlight((highlighted + step + shown.count) % shown.count)
    }

    private func highlight(_ index: Int) {
        highlighted = index
        list.light(index)
    }

    func pick() {
        if shown.indices.contains(highlighted) { onPick?(shown[highlighted]) }
    }

    func close() { glass.close() }

    private final class List: NSView {
        var onPick: ((SlashBlock) -> Void)?
        var onHover: ((Int) -> Void)?
        private var rows: [Row] = []
        private let clock = DisplayClock()
        private var travel: Animated?
        /// The popover rows' own fill, travelling with the pick.
        private let pick: HoverFill = {
            let fill = HoverFill(alpha: 0.055)
            fill.radius = GlassMenu.radius - SlashMenu.padding
            return fill
        }()

        override var isFlipped: Bool { true }

        func fill(_ blocks: [SlashBlock], height: CGFloat) {
            subviews.forEach { $0.removeFromSuperview() }
            setFrameSize(NSSize(width: SlashMenu.width, height: height))
            travel = nil
            addSubview(pick)
            rows = blocks.enumerated().map { index, block in
                let row = Row(title: block.title, symbol: block.symbol)
                row.frame = NSRect(
                    x: SlashMenu.padding, y: SlashMenu.padding + CGFloat(index) * SlashMenu.rowHeight,
                    width: SlashMenu.width - SlashMenu.padding * 2, height: SlashMenu.rowHeight
                )
                row.onPress = { [weak self] in self?.onPick?(block) }
                row.onHover = { [weak self] in self?.onHover?(index) }
                addSubview(row)
                return row
            }
        }

        func light(_ index: Int) {
            pick.show(rows.indices.contains(index), fading: false)
            guard rows.indices.contains(index) else { return }
            let frame = rows[index].frame
            // A filled list shows the plate at once; after that it travels.
            if let travel {
                travel.to(frame.minY)
            } else {
                travel = Animated(clock: clock, law: Motion.faster.bouncy1, x: frame.minY) { [weak self] y in
                    self?.pick.frame = NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
                }
            }
        }
    }

    private final class Row: NSButton {
        var onPress: (() -> Void)?
        var onHover: (() -> Void)?
        private let icon = NSImageView()
        private let label: NSTextField

        init(title: String, symbol: String) {
            label = NSTextField(labelWithString: title)
            super.init(frame: .zero)
            isBordered = false
            self.title = ""
            setAccessibilityLabel(title)
            target = self
            action = #selector(press)
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = Palette.textPrimary
            label.font = .systemFont(ofSize: 13)
            label.textColor = Palette.textPrimary
            label.sizeToFit()
            // The popover rows' own places (`TabMenuRow`).
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.frame = NSRect(x: 9, y: 7, width: 16, height: 16)
            label.frame.origin = NSPoint(x: 29, y: (SlashMenu.rowHeight - label.frame.height) / 2)
            addSubview(icon)
            addSubview(label)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        @objc private func press() { onPress?() }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self
            ))
        }

        override func mouseEntered(with event: NSEvent) { onHover?() }
    }
}

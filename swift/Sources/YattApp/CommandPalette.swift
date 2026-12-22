import AppKit
import YattFFIBindings
import YattUI

/// One line of the ⌘P palette: a command, a task or a note.
struct PaletteItem {
    enum Kind: Equatable { case command, task, note }

    let kind: Kind
    let title: String
    /// Where it is (space · column), or a command's keys.
    var detail = ""
    /// A note's words: searched, and the matching piece is shown.
    var body = ""
    var symbol = ""
    var run: () -> Void = {}
    /// A note found by its words: opens it and takes the palette along,
    /// with the query, in place of `run`.
    var found: ((String) -> Void)?
}

/// Which lines answer the query. Pure, for the tests.
enum PaletteSearch {
    static let limit = 8

    struct Section {
        let kind: PaletteItem.Kind
        let items: [PaletteItem]
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ё", with: "е")
    }

    /// Lower is better; `nil` means no match: every word must be there.
    static func score(_ text: String, _ words: [String]) -> Int? {
        let hay = fold(text)
        guard let first = words.first, words.allSatisfy({ hay.contains($0) }) else { return nil }
        if hay.hasPrefix(first) { return 0 }
        if hay.contains(" " + first) { return 1 }
        return 2
    }

    /// Empty query: the commands alone. Otherwise commands, tasks, notes.
    static func sections(_ items: [PaletteItem], query: String) -> [Section] {
        let words = fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else {
            return [Section(kind: .command, items: items.filter { $0.kind == .command })]
        }
        return [PaletteItem.Kind.command, .task, .note].compactMap { kind in
            let hits = items.enumerated().compactMap { offset, item -> (Int, Int, PaletteItem)? in
                guard item.kind == kind,
                      let score = score(kind == .note ? item.body : item.title, words)
                else { return nil }
                return (score, offset, item)
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .prefix(limit)
            .map { _, _, item in
                var item = item
                if kind == .note {
                    item.detail = [snippet(item.body, words), item.detail]
                        .filter { !$0.isEmpty }.joined(separator: " — ")
                }
                return item
            }
            return hits.isEmpty ? nil : Section(kind: kind, items: hits)
        }
    }

    /// The words round the first match, on one line.
    static func snippet(_ body: String, _ words: [String]) -> String {
        let line = body.replacingOccurrences(of: "\n", with: " ")
        guard let word = words.first,
              let hit = line.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
        else { return String(line.prefix(60)) }
        let start = line.index(hit.lowerBound, offsetBy: -20, limitedBy: line.startIndex) ?? line.startIndex
        let cut = String(line[start...].prefix(60))
        return start == line.startIndex ? cut : "…" + cut
    }
}

/// The ⌘P palette: a glass plate over the window, a field and what it finds.
/// DESIGN-TODO: there is no mock of the palette in Sketch.
@MainActor
final class CommandPalette: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case header(String)
        case item(PaletteItem)
    }

    /// The owner's reference (2026-12-22), in points: one 8 pt inset round
    /// the list, icons on the magnifier's axis, rows concentric to the plate.
    static let width: CGFloat = 632
    static let maxHeight: CGFloat = 440
    static let radius: CGFloat = 24
    static let inset: CGFloat = 8
    private static let fieldHeight: CGFloat = 56
    private static let rowHeight: CGFloat = 36
    private static let headerHeight: CGFloat = 28
    private static let rowGap: CGFloat = 2
    /// The icons' axis, from the plate's edge.
    static let axis: CGFloat = 28
    /// Room round the plate for its shadow.
    private static let margin: CGFloat = 64

    private let panel: GlassMenu.KeyPanel
    /// Shadow, glass and everything on it: it grows and shrinks with the list.
    private let card = NSView()
    private let root = NSView()
    let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: L10n.text("palette-empty"))
    private let plate = PalettePlate(frame: .zero)
    private let shadow = PaletteShadow(frame: .zero)
    private let glass = NSGlassEffectView()
    /// On the way into the capsule: the keys may go, the plate stays.
    private var morphing = false
    private var items: [PaletteItem] = []
    private var rows: [Row] = []
    /// What to show once the window is back from the Dock.
    private var waiting: [PaletteItem] = []

    var isOpen: Bool { panel.isVisible }

    override init() {
        let width = Self.width
        let height = Self.maxHeight
        let margin = Self.margin
        panel = GlassMenu.KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: width + margin * 2, height: height + margin * 2),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.isRestorable = false

        let full = NSRect(x: 0, y: 0, width: width, height: height)
        card.frame = full.offsetBy(dx: margin, dy: margin)
        shadow.frame = full
        shadow.autoresizingMask = [.width, .height]
        card.addSubview(shadow)
        glass.frame = full
        glass.cornerRadius = Self.radius
        // As the reference: the back melts into soft spots under a light
        // tone, not under a flat fill.
        glass.style = .regular
        glass.tintColor = .windowBackgroundColor.withAlphaComponent(0.6)
        glass.autoresizingMask = [.width, .height]
        root.frame = full
        root.wantsLayer = true
        root.layer?.cornerRadius = Self.radius
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        glass.contentView = root
        card.addSubview(glass)
        panel.contentView?.addSubview(card)

        // The thin edge.
        plate.frame = full
        plate.autoresizingMask = [.width, .height]
        root.addSubview(plate)

        // Everything hangs from the top; only the list's height changes.
        let top = height - Self.fieldHeight
        let glyph = NSImageView(frame: NSRect(x: Self.axis - 11, y: top + (Self.fieldHeight - 22) / 2, width: 22, height: 22))
        glyph.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        glyph.contentTintColor = .labelColor
        glyph.autoresizingMask = .minYMargin
        root.addSubview(glyph)

        field.frame = NSRect(x: 55, y: top + (Self.fieldHeight - 22) / 2, width: width - 55 - 20, height: 22)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.textColor = .labelColor
        field.placeholderString = L10n.text("palette-placeholder")
        field.delegate = self
        field.autoresizingMask = .minYMargin
        root.addSubview(field)

        let rule = NSBox(frame: NSRect(x: 0, y: top, width: width, height: 1))
        rule.boxType = .separator
        rule.autoresizingMask = .minYMargin
        root.addSubview(rule)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("palette"))
        column.width = width - Self.inset * 2
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: Self.rowGap)
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        // The table pads half the gap above its first and below its last row.
        let edge = Self.inset - Self.rowGap / 2
        // The list runs to the card's own edge and is cut only by it: the
        // gaps above and below are the content's, not the clip's.
        scroll.frame = NSRect(x: Self.inset, y: 0, width: width - Self.inset * 2, height: top)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: edge, left: 0, bottom: edge, right: 0)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.autoresizingMask = .height
        root.addSubview(scroll)

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.frame = NSRect(x: 0, y: (Self.rowHeight + Self.inset * 2 - 18) / 2, width: width, height: 18)
        root.addSubview(empty)

        NotificationCenter.default.addObserver(
            self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: panel
        )
    }

    /// Shows the palette over `window`, the field empty and focused.
    ///
    /// Only a window in the Dock is brought back first, and the palette waits
    /// for it: `deminiaturize` answers later by taking the keys, on a window
    /// that stood open too, and the palette shut itself a moment after ⌘P.
    func show(_ items: [PaletteItem], over window: NSWindow) {
        guard window.isMiniaturized else { return present(items, over: window) }
        waiting = items
        NotificationCenter.default.addObserver(
            self, selector: #selector(restored(_:)),
            name: NSWindow.didDeminiaturizeNotification, object: window
        )
        window.deminiaturize(nil)
    }

    @objc private func restored(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didDeminiaturizeNotification, object: window
        )
        // After the system's own «make key» for the restored window.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            present(waiting, over: window)
        }
    }

    private func present(_ items: [PaletteItem], over window: NSWindow) {
        self.items = items
        restore()
        field.stringValue = ""
        refresh()
        let frame = window.frame
        panel.setFrameOrigin(NSPoint(
            x: (frame.midX - Self.width / 2 - Self.margin).rounded(),
            y: (frame.maxY - min(120, frame.height * 0.15) - Self.maxHeight - Self.margin).rounded()
        ))
        size(animated: false)
        panel.appearance = window.appearance
        panel.contentView?.alphaValue = 0
        window.addChildWindow(panel, ordered: .above)
        // Over everything of the app's own, as the glass menus stand; set
        // after the adoption, which hands the child its parent's level.
        panel.level = .popUpMenu
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if let content = panel.contentView { Glide.alpha(content, to: 1, law: Motion.faster.eased) }
    }

    // MARK: - Into the capsule

    /// Keeps the plate up while its note opens, whoever takes the keys.
    func hold() { morphing = true }

    /// The same plate shrinks into the capsule at `target` (on screen), its
    /// words melting away; `done` puts the live capsule in its place.
    func morph(to target: NSRect, done: @escaping () -> Void) {
        morphing = true
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            done()
            return vanish()
        }
        let now = panel.convertToScreen(card.convert(card.bounds, to: nil))
        let room = now.union(target).insetBy(dx: -Self.margin, dy: -Self.margin)
        root.autoresizesSubviews = false
        panel.setFrame(room, display: false)
        let from = now.offsetBy(dx: -room.minX, dy: -room.minY)
        let to = target.offsetBy(dx: -room.minX, dy: -room.minY)
        card.frame = from
        plate.frame = root.bounds
        round(target.height / 2)
        for view in root.subviews where view !== plate {
            Glide.alpha(view, to: 0, law: Motion.faster.eased)
        }
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        Glide.value(self, "capsule", from: 0, to: 1, law: Motion.normal.eased, apply: { [weak self] t in
            guard let self else { return }
            card.frame = NSRect(
                x: mix(from.minX, to.minX, t), y: mix(from.minY, to.minY, t),
                width: mix(from.width, to.width, t), height: mix(from.height, to.height, t)
            )
            plate.frame = root.bounds
        }, done: { [weak self] in
            done()
            self?.vanish()
        })
    }

    private func vanish() {
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        morphing = false
    }

    private func round(_ radius: CGFloat) {
        glass.cornerRadius = radius
        root.layer?.cornerRadius = radius
        plate.radius = radius
        shadow.radius = radius
    }

    /// Undoes what the last morph did to the plate.
    private func restore() {
        morphing = false
        panel.setContentSize(NSSize(width: Self.width + Self.margin * 2, height: Self.maxHeight + Self.margin * 2))
        card.frame = NSRect(x: Self.margin, y: Self.margin, width: Self.width, height: Self.maxHeight)
        plate.frame = root.bounds
        root.autoresizesSubviews = true
        for view in root.subviews { view.alphaValue = 1 }
        round(Self.radius)
    }

    func close() {
        guard panel.isVisible else { return }
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if NSApp.isActive { parent?.makeKey() }
    }

    @objc private func resigned() {
        // Another window took the keys: it keeps them.
        guard !morphing else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    // MARK: - Rows

    private func refresh() {
        rows = PaletteSearch.sections(items, query: field.stringValue).flatMap { section in
            let title = switch section.kind {
            case .command: L10n.text("palette-commands")
            case .task: L10n.text("palette-tasks")
            case .note: L10n.text("palette-notes")
            }
            return [Row.header(title)] + section.items.map(Row.item)
        }
        table.reloadData()
        empty.isHidden = !rows.isEmpty
        if let first = rows.indices.first(where: { isItem($0) }) { select(first) }
        size(animated: panel.isVisible)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The card ends one inset under its last row; its top stays put.
    private func size(animated: Bool) {
        let edge = Self.inset - Self.rowGap / 2
        var list = rows.indices.reduce(CGFloat(0)) { $0 + tableView(table, heightOfRow: $1) + Self.rowGap }
        list = rows.isEmpty ? Self.rowHeight + Self.rowGap : list
        let height = min(Self.maxHeight, Self.fieldHeight + list + edge * 2).rounded()
        let frame = NSRect(
            x: Self.margin, y: Self.margin + Self.maxHeight - height, width: Self.width, height: height
        )
        if animated {
            Glide.frame(card, to: frame, spring: Motion.faster.eased)
        } else {
            card.frame = frame
        }
    }

    private func isItem(_ row: Int) -> Bool {
        guard rows.indices.contains(row), case .item = rows[row] else { return false }
        return true
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
    }

    /// Up or down over the headers, round the ends.
    func step(_ delta: Int) {
        let live = rows.indices.filter { isItem($0) }
        guard !live.isEmpty else { return }
        let at = live.firstIndex(of: table.selectedRow) ?? 0
        let row = live[(at + delta + live.count) % live.count]
        select(row)
        table.scrollRowToVisible(row == live.first ? 0 : row)
    }

    func runSelected() {
        guard rows.indices.contains(table.selectedRow), case let .item(item) = rows[table.selectedRow]
        else { return }
        if let found = item.found { return found(field.stringValue) }
        close()
        item.run()
    }

    @objc private func clicked() {
        if isItem(table.clickedRow) {
            select(table.clickedRow)
            runSelected()
        }
    }

    // MARK: - Field

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): step(-1)
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.insertNewline(_:)): runSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        isItem(row) ? Self.rowHeight : Self.headerHeight
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRow() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isItem(row) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return PaletteCell(leading: nil, title: label, detail: nil)
        case let .item(item):
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            let title = NSTextField(labelWithString: item.title)
            title.font = .systemFont(ofSize: 14)
            title.textColor = .labelColor
            let detail = NSTextField(labelWithString: item.detail)
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            return PaletteCell(leading: icon, title: title, detail: detail)
        }
    }
}

/// The soft shadow under the plate, cut out beneath it so it does not show
/// through.
final class PaletteShadow: NSView {
    private let cut = CAShapeLayer()
    var radius = CommandPalette.radius { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 28
        layer?.shadowOffset = CGSize(width: 0, height: -12)
        cut.fillRule = .evenOdd
        layer?.mask = cut
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let shape = NSBezierPath.smooth(bounds, radius: radius).cgPath
        let hole = CGMutablePath()
        hole.addRect(bounds.insetBy(dx: -100, dy: -100))
        hole.addPath(shape)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.shadowPath = shape
        cut.path = hole
        CATransaction.commit()
    }
}

/// The plate's hairline edge; the material under it is the glass.
final class PalettePlate: NSView {
    var radius = CommandPalette.radius { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let edge = NSBezierPath.smooth(bounds.insetBy(dx: 0.25, dy: 0.25), radius: radius - 0.25)
        edge.lineWidth = 0.5
        NSColor.separatorColor.setStroke()
        edge.stroke()
    }
}

/// A quiet plate under the chosen line, concentric to the card's corner.
private final class PaletteRow: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath.smooth(bounds, radius: CommandPalette.radius - CommandPalette.inset).fill()
    }
}

/// Icon on the magnifier's axis, title, and the detail at the far end; both
/// lines cut at the tail.
private final class PaletteCell: NSTableCellView {
    init(leading: NSImageView?, title: NSTextField, detail: NSTextField?) {
        super.init(frame: .zero)
        for view in [leading, title, detail].compactMap({ $0 as NSView? }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        for label in [title, detail].compactMap({ $0 }) {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let axis = CommandPalette.axis - CommandPalette.inset
        if let leading {
            NSLayoutConstraint.activate([
                leading.centerXAnchor.constraint(equalTo: leadingAnchor, constant: axis),
                leading.widthAnchor.constraint(equalToConstant: 20),
                title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: axis + 18),
            ])
        } else {
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: axis - 8).isActive = true
        }
        guard let detail else {
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12).isActive = true
            return
        }
        detail.alignment = .right
        // The title keeps its words longer than the detail does.
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            detail.widthAnchor.constraint(greaterThanOrEqualToConstant: detail.stringValue.isEmpty ? 0 : 120),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

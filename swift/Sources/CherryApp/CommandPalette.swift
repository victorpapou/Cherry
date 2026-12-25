import AppKit
import YattFFIBindings
import CherryUI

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
    /// A card's short name: such a command stands in the row of cards while
    /// the field is empty, and among the commands once something is typed.
    var card = ""
    /// Runs with the palette still up.
    var stays = false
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

/// The ⌘P palette: a white glass plate over the window, a field and what it finds.
/// DESIGN-TODO: there is no mock of the palette in Sketch.
@MainActor
final class CommandPalette: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case cards([PaletteItem])
        case header(String)
        case item(PaletteItem)
    }

    /// The owner's reference (2026-12-22), in points: one 8 pt inset round
    /// the list, icons on the magnifier's axis, rows concentric to the plate.
    static let width: CGFloat = 560
    /// The archive stands in the same plate in place of the commands, which
    /// grows to this at the most (owner 2026-12-23).
    static let archiveWidth: CGFloat = 760
    static let archiveHeight: CGFloat = 620
    static let maxHeight: CGFloat = 440
    /// Rows are as tall as the header's tabs. Rows' and cards' corners are
    /// the plate's less the way to its edge (owner 2026-12-22).
    static let radius: CGFloat = 20
    static let inset: CGFloat = 8
    static let buttonRadius = radius - inset
    /// Where the scroller's knob stops, from the list's top and from its foot
    /// (the owner's mark, 2026-12-22).
    static let scrollStop: CGFloat = 23
    static let scrollHead: CGFloat = 3
    private static let fieldHeight: CGFloat = 56
    private static let rowHeight = SpaceTabs.height
    private static let headerHeight: CGFloat = 28
    private static let cardsHeight: CGFloat = 72
    private static let rowGap: CGFloat = 2
    /// The icons' axis, from the plate's edge.
    static let axis: CGFloat = 28
    private let shell = PaletteWindow(size: NSSize(width: CommandPalette.archiveWidth, height: CommandPalette.archiveHeight))
    private var panel: NSPanel { shell.panel }
    private var card: NSView { shell.card }
    private var root: NSView { shell.root }
    let field = NSTextField()
    private let glyph = NSImageView()
    /// Over the glyph while it is the way back.
    private let back = NSButton()
    /// The archive, while it stands in the commands' place.
    private(set) var library: LibraryView?
    private var onArchiveEnd: (() -> Void)?
    /// What ⌘P lists, for the way back to it from an archive opened by itself.
    var commands: (() -> [PaletteItem])?
    private let table = NSTableView()
    private let scroll = PaletteScroll()
    private let empty = NSTextField(labelWithString: L10n.text("palette-empty"))
    /// On the way into the capsule: the keys may go, the plate stays.
    private var morphing = false
    private var items: [PaletteItem] = []
    private var rows: [Row] = []
    /// The card the keys stand on, and the row that shows them.
    private var picked = 0
    private weak var strip: PaletteCards?
    /// What to show once the window is back from the Dock.
    private var waiting: [PaletteItem] = []
    /// What stands in the field when it shows: empty, or the capsule's words.
    private var query = ""

    var isOpen: Bool { panel.isVisible }

    override init() {
        let width = Self.width
        let height = Self.maxHeight
        super.init()
        shell.onOutside = { [weak self] in self?.close() }
        shell.onResign = { [weak self] in self?.resigned() }

        // Everything hangs from the top; only the list's height changes.
        let top = height - Self.fieldHeight
        // The plate takes its own size in the panel's room before its parts
        // are laid out on it.
        card.frame = Self.plate(width: width, height: height)
        glyph.frame = NSRect(x: Self.axis - 11, y: top + (Self.fieldHeight - 22) / 2, width: 22, height: 22)
        glyph.image = Self.symbol("magnifyingglass")
        glyph.contentTintColor = .labelColor
        glyph.autoresizingMask = .minYMargin
        root.addSubview(glyph)
        back.frame = glyph.frame.insetBy(dx: -5, dy: -5)
        back.autoresizingMask = .minYMargin
        back.isBordered = false
        back.title = ""
        back.target = self
        back.action = #selector(leaveArchive)
        back.refusesFirstResponder = true
        back.setAccessibilityLabel(L10n.text("palette-back"))
        back.isHidden = true
        root.addSubview(back)

        field.frame = NSRect(x: 55, y: top + (Self.fieldHeight - 22) / 2, width: width - 55 - 20, height: 22)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.textColor = .labelColor
        field.placeholderString = L10n.text("palette-placeholder")
        field.delegate = self
        field.autoresizingMask = [.width, .minYMargin]
        root.addSubview(field)

        let rule = Hairline()
        rule.frame = NSRect(x: 0, y: top, width: width, height: Layout.hairline)
        rule.autoresizingMask = [.width, .minYMargin]
        root.addSubview(rule)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("palette"))
        // Rows run the card's whole width and inset themselves, so the
        // system's scroller stands at the card's edge.
        column.width = width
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
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: top)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: edge, left: 0, bottom: edge, right: 0)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.autoresizingMask = [.width, .height]
        root.addSubview(scroll)

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.frame = NSRect(x: 0, y: (Self.rowHeight + Self.inset * 2 - 18) / 2, width: width, height: 18)
        empty.autoresizingMask = .width
        root.addSubview(empty)

    }

    /// Shows the palette over `window`, the field empty and focused.
    ///
    /// Only a window in the Dock is brought back first, and the palette waits
    /// for it: `deminiaturize` answers later by taking the keys, on a window
    /// that stood open too, and the palette shut itself a moment after ⌘P.
    func show(_ items: [PaletteItem], over window: NSWindow, query: String = "") {
        self.query = query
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

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
    }

    /// A plate `width` by `height` in the panel's room: every plate hangs from
    /// the same top, about the same middle.
    private static func plate(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(
            x: PaletteWindow.margin + ((archiveWidth - width) / 2).rounded(),
            y: PaletteWindow.margin + archiveHeight - height, width: width, height: height
        )
    }

    private func present(_ items: [PaletteItem], over window: NSWindow) {
        dropArchive()
        self.items = items
        morphing = false
        field.stringValue = query
        refresh()
        size(animated: false)
        shell.present(over: window, focus: field)
        // The caret after the words, not all of them taken.
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    // MARK: - Into the capsule and back

    /// The plate, on screen.
    var plateRect: NSRect { panel.convertToScreen(card.convert(card.bounds, to: nil)) }

    /// Where the plate would stand with these words, before it shows.
    func plateRect(_ items: [PaletteItem], query: String, over window: NSWindow) -> NSRect {
        self.items = items
        field.stringValue = query
        refresh()
        let origin = shell.origin(over: window)
        return card.frame.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// Keeps the plate up while its note opens, whoever takes the keys.
    func hold() { morphing = true }

    /// Melts away over the capsule that starts in its place. The plate itself
    /// is never reshaped: it comes back whole.
    func leave() {
        guard panel.isVisible, let content = panel.contentView else { return vanish() }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return vanish() }
        panel.ignoresMouseEvents = true
        Glide.alpha(content, to: 0, law: Motion.faster.eased) { [weak self] in
            guard let self, morphing else { return }
            vanish()
        }
    }

    private func vanish() {
        shell.dismiss(keyBack: false)
        panel.ignoresMouseEvents = false
        morphing = false
    }

    func close() {
        guard panel.isVisible else { return }
        shell.dismiss()
        dropArchive()
    }

    // MARK: - The archive

    /// The archive in the commands' place: the field searches it, the glyph
    /// is the way back and the plate grows. Shown over `window` when shut.
    func showArchive(_ library: LibraryView, over window: NSWindow, onEnd: @escaping () -> Void) {
        let standing = panel.isVisible
        if !standing { show(commands?() ?? [], over: window) }
        dropArchive()
        self.library = library
        onArchiveEnd = onEnd
        let width = min(Self.archiveWidth, max(Self.width, window.frame.width - 40))
        let height = min(Self.archiveHeight, max(Self.maxHeight, window.frame.height - 120))
        turnGlyph("chevron.left")
        back.isHidden = false
        field.stringValue = ""
        field.placeholderString = L10n.text("archive-search")
        scroll.isHidden = true
        empty.isHidden = true
        library.wearPlate()
        library.query = nil
        library.onClose = { [weak self] in self?.leaveArchive() }
        library.reload()
        // At its full size from the start, cut by the plate: nothing reflows.
        let size = NSSize(width: width, height: height - Self.fieldHeight)
        root.addSubview(library)
        library.placeFilter(in: root, trailing: root.trailingAnchor, inset: Self.filterInset, row: Self.fieldHeight)
        field.frame.size.width = root.bounds.width - field.frame.minX - Self.filterInset - Layout.titlebarItemSize - 8
        let place = { [weak self, weak library] in
            guard let self, let library else { return }
            library.frame = NSRect(
                x: ((root.bounds.width - size.width) / 2).rounded(), y: root.bounds.height - Self.fieldHeight - size.height,
                width: size.width, height: size.height
            )
        }
        // The field rises by its own height as the plate grows (owner
        // 2026-12-23); the way back puts it down again.
        let end = Self.plate(width: width, height: height).offsetBy(dx: 0, dy: field.frame.height)
        panel.makeFirstResponder(field)
        library.fitFoot()
        guard standing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            card.frame = end
            return place()
        }
        let from = card.frame
        Glide.stop(card, "frame")
        Glide.value(card, "grow", from: 0, to: 1, law: Motion.normal.eased) { [weak self] t in
            guard let self else { return }
            card.frame = NSRect(
                x: from.minX + (end.minX - from.minX) * t, y: from.minY + (end.minY - from.minY) * t,
                width: from.width + (end.width - from.width) * t, height: from.height + (end.height - from.height) * t
            )
            place()
            self.library?.alphaValue = min(max(t, 0), 1)
        }
    }

    private static let filterInset = (fieldHeight - Layout.titlebarItemSize) / 2

    /// Back to the commands, the plate going down to them.
    @objc func leaveArchive() {
        guard library != nil else { return }
        dropArchive()
        refresh()
        panel.makeFirstResponder(field)
    }

    private func dropArchive() {
        guard let library else { return }
        self.library = nil
        Glide.stop(card, "grow")
        library.filter.view.removeFromSuperview()
        library.removeFromSuperview()
        library.alphaValue = 1
        turnGlyph("magnifyingglass")
        back.isHidden = true
        field.stringValue = ""
        field.placeholderString = L10n.text("palette-placeholder")
        field.frame.size.width = root.bounds.width - field.frame.minX - 20
        scroll.isHidden = false
        onArchiveEnd?()
        onArchiveEnd = nil
    }

    private func turnGlyph(_ name: String) {
        guard let image = Self.symbol(name) else { return }
        glyph.setSymbolImage(image, contentTransition: .replace)
    }

    private func resigned() {
        // Another window took the keys: it keeps them.
        guard !morphing else { return }
        shell.dismiss(keyBack: false)
        dropArchive()
    }

    // MARK: - Rows

    private func refresh() {
        picked = 0
        let empty = field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        let cards = empty ? items.filter { !$0.card.isEmpty } : []
        rows = (cards.isEmpty ? [] : [Row.cards(cards)])
            + PaletteSearch.sections(items, query: field.stringValue).flatMap { section in
            let shown = section.items.filter { !empty || $0.card.isEmpty }
            let title = switch section.kind {
            case .command: L10n.text("palette-commands")
            case .task: L10n.text("palette-tasks")
            case .note: L10n.text("palette-notes")
            }
            return shown.isEmpty ? [] : [Row.header(title)] + shown.map(Row.item)
        }
        // A scroller that always shows takes its width off the rows.
        table.tableColumns.first?.width = Self.width - (NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
        table.reloadData()
        self.empty.isHidden = !rows.isEmpty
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
        let frame = Self.plate(width: Self.width, height: height)
        if animated {
            Glide.frame(card, to: frame, spring: Motion.faster.eased)
        } else {
            card.frame = frame
        }
    }

    private func isItem(_ row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .header = rows[row] { return false }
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

    /// Left or right along the cards, round the ends; only while the keys
    /// stand on their row.
    private func slide(_ delta: Int) -> Bool {
        guard rows.indices.contains(table.selectedRow), case let .cards(cards) = rows[table.selectedRow]
        else { return false }
        picked = (picked + delta + cards.count) % cards.count
        strip?.pick(picked)
        return true
    }

    func runSelected() {
        guard rows.indices.contains(table.selectedRow) else { return }
        switch rows[table.selectedRow] {
        case .header: return
        case let .cards(cards): run(cards[picked])
        case let .item(item): run(item)
        }
    }

    private func run(_ item: PaletteItem) {
        if let found = item.found { return found(field.stringValue) }
        if item.stays { return item.run() }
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

    func controlTextDidChange(_ obj: Notification) {
        if let library { library.query = field.stringValue } else { refresh() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if let library {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): library.enterList()
            case #selector(NSResponder.insertNewline(_:)): library.openFirst()
            case #selector(NSResponder.cancelOperation(_:)): leaveArchive()
            default: return false
            }
            return true
        }
        switch selector {
        case #selector(NSResponder.moveLeft(_:)): return slide(-1)
        case #selector(NSResponder.moveRight(_:)): return slide(1)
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
        switch rows[row] {
        case .cards: Self.cardsHeight
        case .header: Self.headerHeight
        case .item: Self.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRow() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isItem(row) }

    /// The keys' card shows only while their row is chosen.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(table.selectedRow), case .cards = rows[table.selectedRow]
        else { strip?.pick(nil); return }
        strip?.pick(picked)
    }

    /// A command's keys as the app's own key plates; anything else in words.
    private static func detail(_ item: PaletteItem) -> NSView {
        if item.kind == .command, !item.detail.isEmpty {
            let keys = NSStackView(views: item.detail.map { KeycapView(String($0)) })
            keys.spacing = 3
            return keys
        }
        let detail = NSTextField(labelWithString: item.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        return detail
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .cards(cards):
            let view = PaletteCards(cards) { [weak self] in self?.run($0) }
            view.pick(tableView.selectedRow == row ? picked : nil)
            strip = view
            return view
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
            return PaletteCell(leading: icon, title: title, detail: Self.detail(item))
        }
    }
}

/// The palette's window: a borderless panel over the app's, the glass plate
/// with its shadow and rim on it. ⌘P and the archive stand in it.
@MainActor
final class PaletteWindow: NSObject {
    /// Room round the plate for its shadow.
    static let margin: CGFloat = 128
    let panel: GlassMenu.KeyPanel
    /// Shadow, glass and everything on it.
    let card = NSView()
    let root = NSView()
    /// A click round the plate.
    var onOutside: (() -> Void)?
    /// Another window took the keys.
    var onResign: (() -> Void)?
    private let size: NSSize

    init(size: NSSize) {
        self.size = size
        let margin = Self.margin
        panel = GlassMenu.KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: size.width + margin * 2, height: size.height + margin * 2),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.isRestorable = false

        let full = NSRect(origin: .zero, size: size)
        card.frame = full.offsetBy(dx: margin, dy: margin)
        let shadow = PaletteShadow(frame: full)
        shadow.autoresizingMask = [.width, .height]
        card.addSubview(shadow)
        let material = PaletteMaterial(frame: full)
        material.radius = CommandPalette.radius
        material.autoresizingMask = [.width, .height]
        root.frame = full
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.cornerRadius = CommandPalette.radius
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        material.contentView = root
        card.addSubview(material)
        // The hairline and the rim stand over the glass, outside its mask.
        let plate = PalettePlate(frame: full.insetBy(dx: -PalettePlate.line, dy: -PalettePlate.line))
        plate.autoresizingMask = [.width, .height]
        card.addSubview(plate)
        panel.contentView?.addSubview(card)
        // The shadow's room is wide: a click there is a click outside.
        let outside = NSClickGestureRecognizer(target: self, action: #selector(clickedAround(_:)))
        outside.delaysPrimaryMouseButtonEvents = false
        panel.contentView?.addGestureRecognizer(outside)
        NotificationCenter.default.addObserver(
            self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: panel
        )
    }

    /// Where the panel stands over `window`.
    func origin(over window: NSWindow) -> NSPoint {
        let frame = window.frame
        return NSPoint(
            x: (frame.midX - size.width / 2 - Self.margin).rounded(),
            y: (frame.maxY - min(120, frame.height * 0.15) - size.height - Self.margin).rounded()
        )
    }

    func present(over window: NSWindow, focus: NSView) {
        panel.setFrameOrigin(origin(over: window))
        panel.appearance = window.appearance
        // At once: no fade of ours and none of the system's.
        panel.animationBehavior = .none
        panel.contentView?.alphaValue = 1
        window.addChildWindow(panel, ordered: .above)
        // Over everything of the app's own, as the glass menus stand; set
        // after the adoption, which hands the child its parent's level.
        panel.level = .popUpMenu
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(focus)
    }

    func dismiss(keyBack: Bool = true) {
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if keyBack, NSApp.isActive { parent?.makeKey() }
    }

    @objc private func clickedAround(_ click: NSClickGestureRecognizer) {
        if !card.frame.contains(click.location(in: panel.contentView)) { onOutside?() }
    }

    @objc private func resigned() { onResign?() }
}

/// The plate's material: the system's glass under a white tone (black on a
/// The palette's list. The knob stops clear of the plate's round corner at the
/// foot; at the head, under the search line, it runs to the rule (owner
/// 2026-12-22).
final class PaletteScroll: SoftScrollView {
    override func tile() {
        super.tile()
        stopKnob(at: CommandPalette.scrollStop, top: CommandPalette.scrollHead)
    }
}

/// The settings window's material, the system's `.menu`, with no tint of our
/// own (owner 2026-12-22). Every plate of ours that floats stands on it.
final class PaletteMaterial: NSVisualEffectView {
    var radius = CommandPalette.radius { didSet { shape() } }
    /// Over the blur, under the words: in light an off-white that gives only
    /// its brightness, the colour stays the blur's. Dark has none.
    private let fill = NSView()

    var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let contentView else { return }
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .menu
        // Its own panel: there is only the desktop and the window behind.
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        fill.wantsLayer = true
        fill.layer?.cornerCurve = .continuous
        fill.frame = bounds
        fill.autoresizingMask = [.width, .height]
        addSubview(fill)
        shape()
        paint()
    }

    private func paint() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        fill.isHidden = dark
        fill.layer?.backgroundColor = CGColor(gray: 0.9607843137, alpha: 1)
        fill.layer?.compositingFilter = "luminosityBlendMode"
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        shape()
    }

    override func updateLayer() {
        super.updateLayer()
        saturate()
    }

    override func layout() {
        super.layout()
        saturate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The blur's layers come with the first pass on screen.
        DispatchQueue.main.async { [weak self] in self?.saturate() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
        DispatchQueue.main.async { [weak self] in self?.saturate() }
    }

    private static let saturationName = "cherry.saturate"

    /// Light only, the blur's colours a quarter richer (owner 2026-12-22).
    /// `CAFilter` is private: without it, or without the blur's layer, the
    /// plate simply stays as the system draws it.
    private func saturate() {
        guard let layer, let backdrop = Self.backdrop(in: layer) else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var filters = backdrop.filters ?? []
        let has = filters.contains { Self.isOurs($0) }
        if dark, has {
            filters.removeAll { Self.isOurs($0) }
            backdrop.filters = filters
        } else if !dark, !has, let filter = Self.saturation(1.25) {
            backdrop.filters = filters + [filter]
        }
    }

    private static func isOurs(_ filter: Any) -> Bool {
        (filter as? NSObject)?.value(forKey: "name") as? String == saturationName
    }

    private static func backdrop(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer" { return layer }
        return layer.sublayers?.lazy.compactMap(backdrop(in:)).first
    }

    private static func saturation(_ amount: CGFloat) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "colorSaturate")?.takeUnretainedValue() as? NSObject
        else { return nil }
        filter.setValue(saturationName, forKey: "name")
        filter.setValue(amount, forKey: "inputAmount")
        return filter
    }

    /// A layer's corner does not cut the blur of what is behind a window; the
    /// mask does.
    private func shape() {
        fill.layer?.cornerRadius = radius
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let radius = radius
        maskImage = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath.smooth(rect, radius: radius).fill()
            return true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The reference's layered shadow, cut out under the plate so it does not show
/// through. The figures are fitted to its pixels: a wide soft one that falls
/// down and a faint one all round.
final class PaletteShadow: NSView {
    private static let layers: [(opacity: Float, blur: CGFloat, drop: CGFloat)] = [(0.27, 38, 20), (0.03, 20, 0)]
    private let casts = PaletteShadow.layers.map { _ in CALayer() }
    private let cut = CAShapeLayer()
    var radius = CommandPalette.radius { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for cast in casts {
            cast.shadowColor = NSColor.black.cgColor
            layer?.addSublayer(cast)
        }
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
        hole.addRect(bounds.insetBy(dx: -200, dy: -200))
        hole.addPath(shape)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (cast, look) in zip(casts, Self.layers) {
            cast.frame = bounds
            cast.shadowPath = shape
            cast.shadowOpacity = look.opacity
            cast.shadowRadius = look.blur
            cast.shadowOffset = CGSize(width: 0, height: -look.drop)
        }
        cut.path = hole
        CATransaction.commit()
    }
}

/// The plate's edge: a half point inside and a point outside, a radius more.
final class PalettePlate: NSView {
    static let line: CGFloat = 1
    var radius = CommandPalette.radius { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let glass = bounds.insetBy(dx: Self.line, dy: Self.line)
        func ring(_ inset: CGFloat, _ width: CGFloat, _ color: NSColor) {
            let path = NSBezierPath.smooth(glass.insetBy(dx: inset, dy: inset), radius: radius - inset)
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
        ring(-0.5, 1, .black.withAlphaComponent(dark ? 0.4 : 0.2))
        ring(0.25, 0.5, .white.withAlphaComponent(dark ? 0.12 : 0.6))
    }
}

/// A quiet plate under the chosen line, concentric to the card's corner.
private final class PaletteRow: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // The cards show their own.
        if subviews.contains(where: { $0 is PaletteCards }) { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath.smooth(
            bounds.insetBy(dx: CommandPalette.inset, dy: 0), radius: CommandPalette.buttonRadius
        ).fill()
    }
}

/// Icon on the magnifier's axis, title, and the detail at the far end; both
/// lines cut at the tail.
private final class PaletteCell: NSTableCellView {
    init(leading: NSImageView?, title: NSTextField, detail: NSView?) {
        super.init(frame: .zero)
        for view in [leading, title, detail].compactMap({ $0 as NSView? }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        for label in [title, detail as? NSTextField].compactMap({ $0 }) {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let axis = CommandPalette.axis
        let end = -(CommandPalette.inset + 12)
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
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: end).isActive = true
            return
        }
        NSLayoutConstraint.activate([
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: end),
        ])
        guard let detail = detail as? NSTextField else { return }
        detail.alignment = .right
        // The title keeps its words longer than the detail does.
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            detail.widthAnchor.constraint(greaterThanOrEqualToConstant: detail.stringValue.isEmpty ? 0 : 120),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The main actions as cards in one row, sharing its width.
private final class PaletteCards: NSView {
    private var cards: [PaletteCard] = []

    init(_ items: [PaletteItem], run: @escaping (PaletteItem) -> Void) {
        super.init(frame: .zero)
        cards = items.map { item in PaletteCard(item) { run(item) } }
        cards.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let gap: CGFloat = 8
        let count = CGFloat(cards.count)
        let wide = (bounds.width - CommandPalette.inset * 2 - gap * (count - 1)) / count
        for (at, card) in cards.enumerated() {
            card.frame = NSRect(
                x: CommandPalette.inset + CGFloat(at) * (wide + gap),
                y: ((bounds.height - PaletteCard.height) / 2).rounded(),
                width: wide, height: PaletteCard.height
            )
        }
    }

    func pick(_ index: Int?) {
        for (at, card) in cards.enumerated() { card.chosen = at == index }
    }
}

private final class PaletteCard: NSButton {
    static let height: CGFloat = 72
    var chosen = false { didSet { needsDisplay = true } }
    private let press: () -> Void

    init(_ item: PaletteItem, press: @escaping () -> Void) {
        self.press = press
        super.init(frame: NSRect(x: 0, y: 0, width: 148, height: Self.height))
        title = ""
        isBordered = false
        let icon = NSImageView(frame: NSRect(x: 0, y: 30, width: frame.width, height: 28))
        icon.autoresizingMask = .width
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        icon.contentTintColor = .labelColor
        addSubview(icon)
        let name = NSTextField(labelWithString: item.card)
        name.font = .systemFont(ofSize: 11)
        name.alignment = .center
        name.frame = NSRect(x: 4, y: 12, width: frame.width - 8, height: 14)
        name.autoresizingMask = .width
        addSubview(name)
        toolTip = item.detail.isEmpty ? item.title : "\(item.title)  \(item.detail)"
        setAccessibilityLabel(item.title)
        refusesFirstResponder = true
        target = self
        action = #selector(pressed)
    }

    /// The button is not flipped for its sign and name, and takes their clicks.
    override var isFlipped: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { press() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(chosen ? 0.1 : 0.04).setFill()
        NSBezierPath.smooth(bounds, radius: CommandPalette.buttonRadius).fill()
        super.draw(dirtyRect)
    }
}

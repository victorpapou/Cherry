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

    static let size = NSSize(width: 560, height: 420)
    private static let fieldHeight: CGFloat = 52

    private let panel: GlassMenu.KeyPanel
    private let root: NSView
    let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: L10n.text("palette-empty"))
    private var items: [PaletteItem] = []
    private var rows: [Row] = []
    /// What to show once the window is back from the Dock.
    private var waiting: [PaletteItem] = []

    var isOpen: Bool { panel.isVisible }

    override init() {
        panel = GlassMenu.KeyPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.isRestorable = false
        let margin = GlassMenu.margin
        panel.setContentSize(NSSize(width: Self.size.width + margin * 2, height: Self.size.height + margin * 2))
        let glass = NSGlassEffectView(frame: NSRect(origin: NSPoint(x: margin, y: margin), size: Self.size))
        glass.cornerRadius = GlassMenu.radius
        glass.contentView = root
        panel.contentView?.addSubview(glass)
        // Clear glass let the board's words through the list: the palette
        // read as if the window lay over it.
        let plate = GlassMenu.ConcentricView(cornerRadius: GlassMenu.radius)
        plate.fill = .windowBackgroundColor.withAlphaComponent(0.92)
        plate.frame = root.bounds
        root.addSubview(plate)

        let width = Self.size.width
        let top = Self.size.height - Self.fieldHeight
        field.frame = NSRect(x: 18, y: top + (Self.fieldHeight - 24) / 2, width: width - 36, height: 24)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.textColor = .labelColor
        field.placeholderString = L10n.text("palette-placeholder")
        field.delegate = self
        root.addSubview(field)

        let rule = NSBox(frame: NSRect(x: 0, y: top, width: width, height: 1))
        rule.boxType = .separator
        root.addSubview(rule)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("palette"))
        column.width = width - 16
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        scroll.frame = NSRect(x: 0, y: 8, width: width, height: top - 8)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        root.addSubview(scroll)

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.frame = NSRect(x: 0, y: top / 2, width: width, height: 18)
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
        field.stringValue = ""
        refresh()
        let frame = window.frame
        let margin = GlassMenu.margin
        panel.setFrameOrigin(NSPoint(
            x: (frame.midX - Self.size.width / 2 - margin).rounded(),
            y: (frame.maxY - min(120, frame.height * 0.15) - Self.size.height - margin).rounded()
        ))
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

    func close() {
        guard panel.isVisible else { return }
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if NSApp.isActive { parent?.makeKey() }
    }

    @objc private func resigned() {
        // Another window took the keys: it keeps them.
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
        table.scroll(.zero)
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
        isItem(row) ? 32 : 26
    }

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
            title.font = .systemFont(ofSize: 13)
            title.textColor = .labelColor
            let detail = NSTextField(labelWithString: item.detail)
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            return PaletteCell(leading: icon, title: title, detail: detail)
        }
    }
}

/// Icon, title, and the detail at the far end; both lines cut at the tail.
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
        if let leading {
            NSLayoutConstraint.activate([
                leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                leading.widthAnchor.constraint(equalToConstant: 18),
                title.leadingAnchor.constraint(equalTo: leading.trailingAnchor, constant: 8),
            ])
        } else {
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2).isActive = true
        }
        guard let detail else {
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2).isActive = true
            return
        }
        detail.alignment = .right
        // The title keeps its words longer than the detail does.
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            detail.widthAnchor.constraint(greaterThanOrEqualToConstant: detail.stringValue.isEmpty ? 0 : 120),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

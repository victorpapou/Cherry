import AppKit

/// The help sheet (owner request 2026-12-12): a native sheet over the main
/// window (`NSWindow.beginSheet` — the file dialogs' API), its list a
/// native `NSTableView` with two columns, the system's group rows for the
/// sections and the system's alternating stripes — nothing repainted. The
/// content comes from the real main menu (every item with a key
/// equivalent), plus the editor's shortcuts that no menu carries.
@MainActor
final class HelpSheetController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    /// One row of the table: a section (a system group row) or a shortcut.
    enum Entry: Equatable {
        case section(String)
        case action(String, String)
    }

    /// The editor's shortcuts that are not in the menus (owner request:
    /// kept in one place). Tab / ⇧Tab / ⌘⌫ and the rest come from the
    /// «Задача» menu; these do not exist anywhere in the menus.
    static let editorEntries: [Entry] = [
        .section("Редактирование"),
        .action("Новая задача", "⏎"),
        .action("Удалить пустую задачу", "⌫"),
        .action("Отметить выполненной", "⌘⏎"),
        .action("Выше / ниже в колонке", "⌘↑ ⌘↓"),
    ]

    /// The entries from the real menu tree: every submenu with keyed items
    /// becomes a section (its title), every item with a key equivalent
    /// becomes a row. The list cannot drift from the real shortcuts.
    static func entries(from mainMenu: NSMenu) -> [Entry] {
        var entries: [Entry] = []
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            let rows: [Entry] = submenu.items.compactMap { entry in
                guard !entry.isSeparatorItem, entry.action != nil,
                      !entry.keyEquivalent.isEmpty
                else { return nil }
                return .action(entry.title, Self.keyCombo(for: entry))
            }
            guard !rows.isEmpty else { continue }
            // The app menu has no title of its own.
            let title = submenu.title.isEmpty ? "Приложение" : submenu.title
            entries.append(.section(title))
            entries.append(contentsOf: rows)
        }
        entries.append(contentsOf: editorEntries)
        return entries
    }

    /// The item's keys as they are shown in menus: the modifier symbols in
    /// the system's order, then the key.
    static func keyCombo(for item: NSMenuItem) -> String {
        var symbols = ""
        let mask = item.keyEquivalentModifierMask
        if mask.contains(.control) { symbols += "⌃" }
        if mask.contains(.option) { symbols += "⌥" }
        if mask.contains(.shift) { symbols += "⇧" }
        if mask.contains(.command) { symbols += "⌘" }
        return symbols + displayKey(item.keyEquivalent)
    }

    private static func displayKey(_ key: String) -> String {
        switch key {
        case "\r": return "⏎"
        case "\t": return "⇥"
        case "\u{1b}": return "⎋"
        case "\u{8}": return "⌫"
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "→"
        case "\u{F703}": return "←"
        default: return key.uppercased()
        }
    }

    private var entries: [Entry] = []

    private enum Metrics {
        static let scrollHeight: CGFloat = 420
        static let cellPadding: CGFloat = 4
    }

    /// The sheet window: presented on the main window through
    /// `NSWindow.beginSheet`. Borderless — the titled chrome overlaps the
    /// content here (the title is the heading inside the list's window),
    /// and the system's sheet shadow frames it.
    func makeSheetWindow() -> NSWindow {
        let window = NSWindow(contentViewController: self)
        window.title = "Сочетания клавиш"
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        return window
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 528))

        entries = Self.entries(from: NSApp.mainMenu ?? NSMenu())

        // The window's heading above the list (owner request 2026-12-12:
        // the first section of the menu must not stand in for the title).
        let title = NSTextField(labelWithString: "Сочетания клавиш")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(title)

        // The native table: two columns, the header hidden, the system's
        // group rows and alternating stripes. The trailing inset keeps the
        // scrollbar beside the rows, not over them.
        let table = NSTableView()
        let actionColumn = NSTableColumn(identifier: .init("action"))
        actionColumn.title = "Действие"
        actionColumn.width = 300
        actionColumn.minWidth = 120
        table.addTableColumn(actionColumn)
        let keysColumn = NSTableColumn(identifier: .init("keys"))
        keysColumn.title = "Сочетание"
        keysColumn.width = 140
        keysColumn.minWidth = 60
        keysColumn.resizingMask = .autoresizingMask
        table.addTableColumn(keysColumn)

        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        // The rows size themselves from the cells' Auto Layout — no manual
        // height tuning (owner request 2026-12-12).
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.focusRingType = .none
        table.usesAlternatingRowBackgroundColors = true
        table.style = .inset
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 20)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        table.translatesAutoresizingMaskIntoConstraints = false

        // «Понятно» closes the sheet: ⏎ is the default button, Esc rides a
        // hidden cancel button — the standard sheet pattern.
        let done = NSButton(title: "Понятно", target: self, action: #selector(close))
        done.bezelStyle = .rounded
        done.controlSize = .large
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(done)

        let cancel = NSButton(title: "", target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        cancel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.widthAnchor.constraint(equalToConstant: 0),
            cancel.heightAnchor.constraint(equalToConstant: 0),
        ])

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            // The list's own height: more rows scroll.
            scroll.heightAnchor.constraint(equalToConstant: Metrics.scrollHeight),
            scroll.bottomAnchor.constraint(equalTo: done.topAnchor, constant: -16),

            table.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            table.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            table.bottomAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.bottomAnchor),

            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
        ])

        // The window's height from the same constants: `beginSheet` takes
        // the frame from the view — a mismatch compresses the layout.
        root.frame = NSRect(
            x: 0,
            y: 0,
            width: 460,
            height: 16 + title.intrinsicContentSize.height + 8
                + Metrics.scrollHeight + 16 + done.intrinsicContentSize.height + 16
        )

        view = root
    }

    /// Ends the sheet (`NSWindow.endSheet` — the counterpart of the file
    /// dialogs' presentation). Internal for the tests.
    @objc func close() {
        guard let sheet = view.window, let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet)
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .section = entries[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        // Every cell is an `NSTableCellView` with Auto Layout: the content
        // is centred vertically in the row (owner request 2026-12-12); the
        // automatic row heights take the padding from the cell.
        if case .section(let sectionTitle) = entries[row] {
            let cell = tableView.makeView(
                withIdentifier: .init("group"), owner: self
            ) as? NSTableCellView ?? Self.makePaddedCell()
            cell.identifier = .init("group")
            let label: NSTextField
            if let existing = cell.textField {
                label = existing
            } else {
                label = NSTextField(labelWithString: "")
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    label.topAnchor.constraint(
                        greaterThanOrEqualTo: cell.topAnchor, constant: Metrics.cellPadding
                    ),
                    label.bottomAnchor.constraint(
                        lessThanOrEqualTo: cell.bottomAnchor, constant: -Metrics.cellPadding
                    ),
                ])
                cell.textField = label
            }
            label.stringValue = sectionTitle
            label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            return cell
        }
        guard case .action(let name, let keys) = entries[row] else { return nil }

        let isKeys = tableColumn?.identifier.rawValue == "keys"
        if isKeys {
            let cell = tableView.makeView(
                withIdentifier: .init("keys"), owner: self
            ) as? NSTableCellView ?? Self.makePaddedCell()
            cell.identifier = .init("keys")

            let keysView: KbdKeysView
            if let existing = cell.subviews.compactMap({ $0 as? KbdKeysView }).first {
                keysView = existing
            } else {
                keysView = KbdKeysView(keys: "")
                keysView.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(keysView)
                NSLayoutConstraint.activate([
                    keysView.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                    keysView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    keysView.topAnchor.constraint(
                        greaterThanOrEqualTo: cell.topAnchor, constant: Metrics.cellPadding
                    ),
                    keysView.bottomAnchor.constraint(
                        lessThanOrEqualTo: cell.bottomAnchor, constant: -Metrics.cellPadding
                    ),
                ])
            }
            keysView.setKeys(keys)
            return cell
        }

        let cell = tableView.makeView(
            withIdentifier: .init("name"), owner: self
        ) as? NSTableCellView ?? Self.makePaddedCell()
        cell.identifier = .init("name")
        let label: NSTextField
        if let existing = cell.textField {
            label = existing
        } else {
            label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.topAnchor.constraint(
                    greaterThanOrEqualTo: cell.topAnchor, constant: Metrics.cellPadding
                ),
                label.bottomAnchor.constraint(
                    lessThanOrEqualTo: cell.bottomAnchor, constant: -Metrics.cellPadding
                ),
            ])
            cell.textField = label
        }
        label.stringValue = name
        return cell
    }

    private static func makePaddedCell() -> NSTableCellView {
        NSTableCellView()
    }
}

// CUSTOM-VIEW: нативного kbd-контрола в AppKit нет — «клавиши» сочетания
// рисуются минимальными системными материалами: заливка
// `quaternarySystemFill`, тонкая рамка `separatorColor`, текст
// `secondaryLabelColor`, системный шрифт `.small`. Один переиспользуемый
// класс для всех строк таблицы. Плашки живут в транзитном шите — цвета
// слоёв резолвятся один раз при сборке (паттерн `BoardView.applyTheme`).
final class KbdKeysView: NSView {
    private enum Metrics {
        static let plateHeight: CGFloat = 20
        static let plateMinWidth: CGFloat = 20
        static let plateRadius: CGFloat = 4
        static let plateGap: CGFloat = 3
        static let groupGap: CGFloat = 10
    }

    private let stack = NSStackView()
    private(set) var plateCount = 0
    private(set) var groupCount = 0

    init(keys: String) {
        super.init(frame: .zero)
        setKeys(keys)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The combo's keys: groups (single combos) separated by spaces, each
    /// key of a group — its own plate («⌘↑ ⌘↓» — two groups of two).
    func setKeys(_ keys: String) {
        stack.removeFromSuperview()
        subviews.forEach { $0.removeFromSuperview() }
        plateCount = 0
        groupCount = 0

        addSubview(stack)
        stack.orientation = .horizontal
        stack.spacing = Metrics.plateGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Metrics.plateHeight),
        ])

        let groups = keys.split(separator: " ").map(String.init)
        groupCount = groups.count
        for (groupIndex, group) in groups.enumerated() {
            var lastPlateInGroup: NSView?
            for symbol in group.map({ String($0) }) {
                let plate = Self.makePlate(symbol)
                stack.addArrangedSubview(plate)
                plateCount += 1
                lastPlateInGroup = plate
            }
            if groupIndex < groups.count - 1, let last = lastPlateInGroup {
                stack.setCustomSpacing(Metrics.groupGap, after: last)
            }
        }
    }

    private static func makePlate(_ symbol: String) -> NSView {
        let plate = NSView()
        plate.wantsLayer = true
        plate.layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        plate.layer?.borderColor = NSColor.separatorColor.cgColor
        plate.layer?.borderWidth = 1
        plate.layer?.cornerRadius = Metrics.plateRadius
        plate.layer?.masksToBounds = true
        plate.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: symbol)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        plate.addSubview(label)
        NSLayoutConstraint.activate([
            plate.widthAnchor.constraint(
                greaterThanOrEqualToConstant: Metrics.plateMinWidth
            ),
            plate.heightAnchor.constraint(equalToConstant: Metrics.plateHeight),
            label.centerXAnchor.constraint(equalTo: plate.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
        ])
        return plate
    }
}

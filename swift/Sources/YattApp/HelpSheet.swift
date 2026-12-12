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
    /// «Задача» menu; these do not exist anywhere in the menus. Several
    /// combos of one action are separated by « / ».
    static let editorEntries: [Entry] = [
        .section("Редактирование"),
        .action("Новая задача", "↩"),
        .action("Удалить пустую задачу", "⌫"),
        .action("Отметить выполненной", "⌘↩"),
        .action("Выше / ниже в колонке", "⌘↓ / ⌘↑"),
    ]

    /// The entries from the real menu tree: every submenu with keyed items
    /// becomes a section (its title), every item with a key equivalent
    /// becomes a row. The list cannot drift from the real shortcuts: each
    /// action keeps exactly its own combos, without repeats.
    static func entries(from mainMenu: NSMenu) -> [Entry] {
        var entries: [Entry] = []
        var seen = Set<String>()
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            let rows: [Entry] = submenu.items.compactMap { entry in
                guard !entry.isSeparatorItem, entry.action != nil,
                      !entry.keyEquivalent.isEmpty
                else { return nil }
                let combo = Self.keyCombo(for: entry)
                // The same action with the same keys twice is a repeat.
                guard seen.insert("\(entry.title)\u{0}\(combo)").inserted
                else { return nil }
                return .action(entry.title, combo)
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
    /// the standard macOS order (⌃ ⌥ ⇧ ⌘), then the key.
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
        case "\r": return "↩"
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
        static let cellPadding: CGFloat = 2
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
        actionColumn.width = 280
        actionColumn.minWidth = 120
        table.addTableColumn(actionColumn)
        let keysColumn = NSTableColumn(identifier: .init("keys"))
        keysColumn.title = "Сочетание"
        keysColumn.width = 160
        keysColumn.minWidth = 80
        keysColumn.resizingMask = .autoresizingMask
        table.addTableColumn(keysColumn)

        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        // The rows size themselves from the cells' Auto Layout — compact,
        // no extra air (owner request 2026-12-12).
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = NSSize(width: 0, height: 1)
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
        // The section rows: the system styles the group row, the label
        // carries the title in the standard group look.
        if case .section(let sectionTitle) = entries[row] {
            let cell = tableView.makeView(
                withIdentifier: .init("group"), owner: self
            ) as? NSTableCellView ?? NSTableCellView()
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
        guard let tableColumn else { return nil }

        if tableColumn.identifier.rawValue == "keys" {
            let cell = tableView.makeView(
                withIdentifier: .init("shortcut"), owner: self
            ) as? ShortcutCellView ?? ShortcutCellView()
            cell.identifier = .init("shortcut")
            // `configure` fully replaces the content — the reused cell
            // carries no plates of the previous row.
            cell.configure(shortcuts: keys)
            return cell
        }

        let cell = tableView.makeView(
            withIdentifier: .init("name"), owner: self
        ) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = .init("name")
        let label: NSTextField
        if let existing = cell.textField {
            label = existing
        } else {
            label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                // At least 12 pt of air to the keys column.
                label.trailingAnchor.constraint(
                    lessThanOrEqualTo: cell.trailingAnchor, constant: -12
                ),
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
}

// CUSTOM-VIEW: нативного kbd-контрола в AppKit нет — «клавиши» сочетания
// рисуются минимальными системными материалами: заливка
// `quaternarySystemFill`, тонкая рамка `separatorColor`, текст
// `secondaryLabelColor`, системный шрифт `.small`. Ячейка таблицы со своим
// `configure`: повторно используемая ячейка полностью заменяет содержимое —
// плашки предыдущей строки не накапливаются. Плашки живут в транзитном
// шите — цвета слоёв резолвятся один раз при сборке (паттерн
// `BoardView.applyTheme`).
final class ShortcutCellView: NSTableCellView {
    private enum Metrics {
        static let plateHeight: CGFloat = 16
        static let plateMinWidth: CGFloat = 20
        static let plateRadius: CGFloat = 4
        static let plateGap: CGFloat = 4
        static let cellPadding: CGFloat = 2
    }

    /// The plates of one action; several combos are separated by « / ».
    let keysStack = NSStackView()

    /// The combos the cell shows now — for the tests.
    private(set) var shortcutTexts: [String] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        keysStack.orientation = .horizontal
        keysStack.spacing = Metrics.plateGap
        // The plates never yield: the name column's label truncates first.
        keysStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        keysStack.setContentHuggingPriority(.required, for: .horizontal)
        keysStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keysStack)

        NSLayoutConstraint.activate([
            keysStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            keysStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            keysStack.topAnchor.constraint(
                greaterThanOrEqualTo: topAnchor, constant: Metrics.cellPadding
            ),
            keysStack.bottomAnchor.constraint(
                lessThanOrEqualTo: bottomAnchor, constant: -Metrics.cellPadding
            ),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Fully replaces the content: the old plates are removed, the new ones
    /// are built from the combo string. Every key of a combo — its own
    /// plate («⌘Q» — ⌘, then Q); several combos of one action are plates
    /// through « / » («⌘↓ / ⌘↑»).
    func configure(shortcuts: String) {
        for plate in keysStack.arrangedSubviews {
            keysStack.removeArrangedSubview(plate)
            plate.removeFromSuperview()
        }
        shortcutTexts = shortcuts
            .components(separatedBy: " / ")
            .filter { !$0.isEmpty }
        for (index, combo) in shortcutTexts.enumerated() {
            if index > 0 {
                let slash = NSTextField(labelWithString: "/")
                slash.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                slash.textColor = .secondaryLabelColor
                keysStack.addArrangedSubview(slash)
            }
            for key in combo.map({ String($0) }) {
                keysStack.addArrangedSubview(Self.makePlate(key))
            }
        }
    }

    private static func makePlate(_ text: String) -> NSView {
        let plate = NSView()
        plate.wantsLayer = true
        plate.layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        plate.layer?.borderColor = NSColor.separatorColor.cgColor
        plate.layer?.borderWidth = 1
        plate.layer?.cornerRadius = Metrics.plateRadius
        plate.layer?.masksToBounds = true
        plate.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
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

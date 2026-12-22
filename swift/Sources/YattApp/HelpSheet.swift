import AppKit
import YattUI

private final class ListDocument: NSView {
    override var isFlipped: Bool { true }

    /// The columns follow the list's width, which a scroller that is always
    /// shown takes from.
    override func layout() {
        super.layout()
        guard let table = subviews.first as? NSTableView, table.numberOfColumns == 2 else { return }
        table.layoutSubtreeIfNeeded()
        table.tableColumns[1].width = max(80, table.bounds.width - table.tableColumns[0].width)
    }
}

/// A rounded stripe as wide as the button under the list.
private final class StripedRow: NSTableRowView {
    var striped = false

    override func drawBackground(in dirtyRect: NSRect) {
        guard striped else { return }
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        TaskImages.continuous(bounds.insetBy(dx: HelpSheetController.stripeInset, dy: 0), 8).fill()
    }
}

private final class PanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Metrics's «Done»: a light solid capsule with a hairline, not glass.
final class SheetButton: HoverHoldButton {
    override var isHighlighted: Bool {
        didSet { needsDisplay = true }
    }

    /// The white wash of the capsule, by theme and state.
    static func fill(dark: Bool, hovered: Bool, pressed: Bool) -> CGFloat {
        if dark { return pressed ? 0.2 : hovered ? 0.15 : 0.1 }
        return pressed ? 0.45 : hovered ? 0.65 : 0.85
    }

    override func hoverChanged() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let plate = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: plate, xRadius: plate.height / 2, yRadius: plate.height / 2)
        NSColor(white: 1, alpha: Self.fill(dark: dark, hovered: hovered, pressed: isHighlighted)).setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.stroke()
        let text = NSAttributedString(string: title, attributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
        ])
        text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: bounds.midY - text.size().height / 2))
    }
}

private final class Frost: NSView {
    var radius: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.72).setFill()
        TaskImages.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius).fill()
    }
}

private final class Scrim: NSView, PointerZones {
    var onClick: (() -> Void)?
    var passes = false

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.18).setFill()
        bounds.fill(using: .sourceOver)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { passes ? nil : super.hitTest(point) }
    override func mouseDown(with event: NSEvent) { onClick?() }
    // The panel is key, not this window: without this the first click only
    // woke the window, and closing took two.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? { .arrow }
}

/// The clear room around the plate, where the shadow is: a click there is a
/// click outside.
private final class Room: NSView {
    var plate: NSView?
    var onClickOutside: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        // Clicks nothing on the plate took climb up here too.
        guard let plate, !plate.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClickOutside?()
    }
}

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

    /// The editor's keys, which the menus do not carry or name otherwise.
    /// The section comes first. Several combos are separated by « / ».
    static let editorEntries: [Entry] = [
        .section(L10n.HelpSheet.sectionEditing),
        .action(L10n.HelpSheet.newTask, "↩"),
        .action(L10n.HelpSheet.deleteEmpty, "⌫"),
        .action(L10n.HelpSheet.indent, "⇥ / ⇧⇥"),
        .action(L10n.HelpSheet.moveVertical, "⌘↑ / ⌘↓"),
        .action(L10n.HelpSheet.moveAcross, "⌘← / ⌘→"),
        .action(L10n.HelpSheet.openSpace, "⌘1 / ⌘9"),
        .action(L10n.HelpSheet.selectItem, "⎋"),
        .action(L10n.HelpSheet.duplicate, "⌘D"),
        .action(L10n.HelpSheet.dragCopy, "⌥"),
        .action(L10n.HelpSheet.addToSelection, "⌘"),
        .action(L10n.HelpSheet.openInspector, "⌥"),
        .action(L10n.HelpSheet.timeLog, "⌘L"),
        .action(L10n.HelpSheet.extendSelection, "⇧↑ / ⇧↓"),
    ]

    private static let ownPrefix = "cherry."

    /// Marks the items this app put into its menu. macOS adds its own
    /// (dictation, emoji, autofill…) later, without the mark.
    static func markOwn(_ menu: NSMenu) {
        for item in menu.items {
            item.identifier = NSUserInterfaceItemIdentifier(ownPrefix + item.title)
            if let submenu = item.submenu { markOwn(submenu) }
        }
    }

    private static let systemActions: Set<String> = [
        "startDictation:", "orderFrontCharacterPalette:",
        "performMiniaturize:", "performClose:", "toggleFullScreen:",
    ]

    private static func isListed(_ item: NSMenuItem) -> Bool {
        !item.isSeparatorItem && !item.isHidden && !item.isAlternate
            && !item.keyEquivalent.isEmpty
            && item.identifier?.rawValue.hasPrefix(ownPrefix) == true
            && !systemActions.contains(item.action.map(NSStringFromSelector) ?? "")
    }

    /// The editor's section, then every menu that has items of ours with a
    /// key: all of them, submenus included.
    static func entries(from mainMenu: NSMenu) -> [Entry] {
        func keyed(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item -> [NSMenuItem] in
                if item.isHidden { return [] }
                return (isListed(item) ? [item] : []) + (item.submenu.map(keyed) ?? [])
            }
        }
        var entries = editorEntries
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            let rows = keyed(submenu).map { Entry.action($0.title, keyCombo(for: $0)) }
            guard !rows.isEmpty else { continue }
            // The app menu has no title of its own.
            entries.append(.section(submenu.title.isEmpty ? L10n.HelpSheet.sectionApp : submenu.title))
            entries.append(contentsOf: rows)
        }
        return entries
    }

    /// The item's keys as menus show them: 🌐, then ⌃ ⌥ ⇧ ⌘, then the key.
    static func keyCombo(for item: NSMenuItem) -> String {
        let key = item.keyEquivalent
        var mask = item.keyEquivalentModifierMask
        // Backtab, and a capital letter, stand for ⇧.
        if key == "\u{19}" || (key != key.lowercased() && key == key.uppercased()) {
            mask.insert(.shift)
        }
        var symbols = ""
        if mask.contains(.function) { symbols += "🌐" }
        if mask.contains(.control) { symbols += "⌃" }
        if mask.contains(.option) { symbols += "⌥" }
        if mask.contains(.shift) { symbols += "⇧" }
        if mask.contains(.command) { symbols += "⌘" }
        return symbols + displayKey(key)
    }

    private static func displayKey(_ key: String) -> String {
        switch key {
        case "\r", "\u{3}": return "↩"
        case "\t", "\u{19}": return "⇥"
        case "\u{1b}": return "⎋"
        case "\u{8}", "\u{7F}": return "⌫"
        case "\u{F728}": return "⌦"
        case " ": return L10n.Common.keySpace
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "←"
        case "\u{F703}": return "→"
        default:
            if let code = key.unicodeScalars.first?.value, (0xF704...0xF70F).contains(code) {
                return "F\(code - 0xF704 + 1)"
            }
            return key.uppercased()
        }
    }

    /// One plate per modifier, one for the key («F12», «Пробел»).
    static func plates(of combo: String) -> [String] {
        var rest = Substring(combo)
        var plates: [String] = []
        while let first = rest.first, "🌐⌃⌥⇧⌘".contains(first), rest.count > 1 {
            plates.append(String(rest.removeFirst()))
        }
        if !rest.isEmpty { plates.append(String(rest)) }
        return plates
    }

    private var entries: [Entry] = []

    /// The stripes and the button share their edges.
    nonisolated fileprivate static let stripeInset: CGFloat = 20

    private enum Metrics {
        static let width: CGFloat = 420
        /// The clear room around the plate: its shadow must not meet the
        /// window's edge (it was cut there into stray corners).
        static let room: CGFloat = 48
        static let scrollHeight: CGFloat = 580
        /// The list's soft edge under the button.
        static let footFade: CGFloat = 88
        /// The app icon's picture has this much clear room around its tile.
        static let iconClear: CGFloat = 3
        static let gap: CGFloat = 16
        /// Metrics's sheet (owner 2026-12-13): the app's icon on top, a glass
        /// slab with wide corners, one button across the foot.
        static let icon: CGFloat = 32
        static let radius: CGFloat = 32
        static let buttonHeight: CGFloat = 32
        static let buttonMargin = HelpSheetController.stripeInset
        static let rowPadY: CGFloat = 6
        /// Text, headings and the icon: 10 pt inside the stripe.
        static let rowPadX: CGFloat = 30
        static let sectionExtra: CGFloat = 8
    }

    /// The panel over the main window, as Metrics shows its own (owner
    /// 2026-12-13). Not `beginSheet`: a system sheet draws its own plate
    /// behind the glass, with tighter corners — a second, white frame.
    func makePanelWindow() -> NSWindow {
        let window = PanelWindow(contentViewController: self)
        window.title = L10n.HelpSheet.title
        window.styleMask = [.borderless]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        return window
    }

    /// The window the panel lies over; nil when not shown.
    private weak var host: NSWindow?
    private var scrim: Scrim?

    static func isShown(over window: NSWindow) -> Bool {
        window.childWindows?.contains { $0 is PanelWindow } == true
    }

    private func centre(_ panel: NSWindow) {
        guard let host else { return }
        panel.setFrameOrigin(NSPoint(
            x: (host.frame.midX - panel.frame.width / 2).rounded(),
            y: (host.frame.midY - panel.frame.height / 2).rounded()
        ))
    }

    @objc private func hostResized() {
        view.window.map(centre)
    }

    /// Dims the whole window, its toolbar too, and takes its clicks.
    func present(over parent: NSWindow) {
        guard !Self.isShown(over: parent), let frameView = parent.contentView?.superview else { return }
        let panel = makePanelWindow()
        host = parent
        let scrim = Scrim(frame: frameView.bounds)
        scrim.autoresizingMask = [.width, .height]
        scrim.onClick = { [weak self] in self?.close() }
        scrim.alphaValue = 0
        frameView.addSubview(scrim)
        self.scrim = scrim
        centre(panel)
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostResized), name: NSWindow.didResizeNotification, object: parent
        )
        pose(0)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        Glide.alpha(scrim, to: 1)
        Glide.value(self, "shown", from: 0, to: 1, law: Motion.normal.bouncy2, apply: { [weak self] in
            self?.pose($0)
        })
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Metrics.width, height: 560))

        entries = Self.entries(from: NSApp.mainMenu ?? NSMenu())
        Keyboard.practised = entries.flatMap { entry -> [Set<String>] in
            guard case .action(_, let keys) = entry else { return [] }
            return keys.components(separatedBy: " / ").map {
                Set(Self.plates(of: $0).map { $0 == L10n.Common.keySpace ? "␣" : $0 })
            }
        }.filter { !$0.isSubset(of: Keyboard.modifiers) }

        // The window's heading above the list (owner request 2026-12-12:
        // the first section of the menu must not stand in for the title).
        let title = NSTextField(labelWithString: L10n.HelpSheet.title)
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        // The native table: two columns, the header hidden, the system's
        // group rows and alternating stripes. The trailing inset keeps the
        // scrollbar beside the rows, not over them.
        let table = NSTableView()
        let actionColumn = NSTableColumn(identifier: .init("action"))
        actionColumn.title = L10n.HelpSheet.action
        actionColumn.width = 300
        actionColumn.minWidth = 120
        table.addTableColumn(actionColumn)
        let keysColumn = NSTableColumn(identifier: .init("keys"))
        keysColumn.title = L10n.HelpSheet.combo
        keysColumn.width = 160
        keysColumn.minWidth = 80
        keysColumn.resizingMask = .autoresizingMask
        table.addTableColumn(keysColumn)

        table.headerView = nil
        // The glass shows through the list.
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        // The rows size themselves from the cells' Auto Layout — compact,
        // no extra air (owner request 2026-12-12).
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = .zero
        table.floatsGroupRows = false
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.focusRingType = .none
                // The Finder's rounded stripes are `StripedRow`'s: the system's inset
        // style would not put the text on the title's edge.
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let scroll = SoftScrollView()
        scroll.fadeTop = 24
        scroll.fadeBottom = Metrics.footFade
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Metrics.footFade, right: 0)
        // The list runs edge to edge, so the scroller sits at the window's
        // edge; the rows keep their margins inside it.
        let document = ListDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(table)
        // The heading scrolls away with the list.
        document.addSubview(icon)
        document.addSubview(title)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        table.translatesAutoresizingMaskIntoConstraints = false

        // «Понятно» closes the sheet: ⏎ is the default button, Esc rides a
        // hidden cancel button — the standard sheet pattern.
        let done = SheetButton(title: L10n.Common.ok, target: self, action: #selector(close))
        done.isBordered = false
        done.font = .systemFont(ofSize: 13, weight: .semibold)
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(done)


        let cancel = NSButton(title: "", target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        cancel.isBordered = false  // a bordered one shows a sliver even at 0×0
        cancel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.widthAnchor.constraint(equalToConstant: 0),
            cancel.heightAnchor.constraint(equalToConstant: 0),
        ])

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Metrics.rowPadX - Metrics.iconClear),
            icon.topAnchor.constraint(equalTo: document.topAnchor, constant: Metrics.rowPadX - Metrics.iconClear),
            icon.widthAnchor.constraint(equalToConstant: Metrics.icon),
            icon.heightAnchor.constraint(equalToConstant: Metrics.icon),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            // The list's own height: more rows scroll.
            scroll.heightAnchor.constraint(equalToConstant: Metrics.scrollHeight),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),

            table.leadingAnchor.constraint(
                equalTo: document.leadingAnchor, constant: 0
            ),
            table.trailingAnchor.constraint(
                equalTo: document.trailingAnchor, constant: 0
            ),
            table.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: Metrics.gap - 6),
            table.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            done.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.buttonMargin),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.buttonMargin),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.buttonMargin),
            done.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])

        // The window's height from the same constants: `beginSheet` takes
        // the frame from the view — a mismatch compresses the layout.
        root.frame = NSRect(
            x: 0,
            y: 0,
            width: Metrics.width,
            height: Metrics.scrollHeight
        )

        let holder = Room(frame: root.frame.insetBy(dx: -Metrics.room, dy: -Metrics.room))
        holder.plate = root
        holder.onClickOutside = { [weak self] in self?.close() }
        holder.frame.origin = .zero
        root.setFrameOrigin(NSPoint(x: Metrics.room, y: Metrics.room))
        holder.wantsLayer = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: root.bounds)
            glass.cornerRadius = Metrics.radius
            glass.autoresizingMask = [.width, .height]
            // Frosted enough to read over anything behind, as Metrics's is.
            let frost = Frost(frame: root.bounds)
            frost.autoresizingMask = [.width, .height]
            frost.radius = Metrics.radius
            root.addSubview(frost, positioned: .below, relativeTo: nil)
            root.addSubview(glass, positioned: .below, relativeTo: nil)
        }
        root.wantsLayer = true
        // The window casts none: the plate's own soft one, with room to fall.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        root.shadow = shadow
        holder.addSubview(root)
        plate = root
        view = holder
    }

    /// The plate with everything on it; `view` is the clear room around it.
    private(set) var plate = NSView()

    /// 0 is away, 1 in place: it grows the last few percent and settles, as
    /// the system's alerts do.
    private func pose(_ shown: CGFloat) {
        guard let panel = view.window, let layer = plate.layer else { return }
        let scale = 0.9 + 0.1 * shown
        let size = plate.bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The layer hangs by its corner: keep the middle where it is.
        layer.setAffineTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: size.width * (1 - scale) / 2, ty: size.height * (1 - scale) / 2 - 8 * (1 - shown)
        ))
        CATransaction.commit()
        panel.alphaValue = min(max(shown * 1.6, 0), 1)
    }

    /// Ends the sheet (`NSWindow.endSheet` — the counterpart of the file
    /// dialogs' presentation). Internal for the tests.
    @objc func close() {
        guard let panel = view.window, let parent = host else { return }
        host = nil
        Keyboard.practised = []
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: parent)
        parent.makeKeyAndOrderFront(nil)
        // It goes the way it came, quicker and without the bounce.
        panel.ignoresMouseEvents = true
        Glide.value(self, "shown", from: 1, to: 0, law: Motion.faster.eased, apply: { [self] in
            pose($0)
        }, done: {
            parent.removeChildWindow(panel)
            panel.orderOut(nil)
        })
        if let scrim {
            self.scrim = nil
            // It lets go of the clicks at once and fades on its own.
            scrim.passes = true
            Glide.alpha(scrim, to: 0) { scrim.removeFromSuperview() }
        }
    }

    // MARK: - NSTableView

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = StripedRow()
        // Every section starts with a filled row (owner 2026-12-13).
        if case .action = entries[row] {
            let section = entries[..<row].lastIndex { if case .section = $0 { true } else { false } } ?? -1
            view.striped = (row - section) % 2 == 1
        }
        return view
    }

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
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Metrics.rowPadX),
                    label.topAnchor.constraint(
                        equalTo: cell.topAnchor, constant: Metrics.rowPadY + Metrics.sectionExtra
                    ),
                    label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -Metrics.rowPadY),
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
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Metrics.rowPadX),
                label.trailingAnchor.constraint(
                    lessThanOrEqualTo: cell.trailingAnchor, constant: -Metrics.rowPadX
                ),
                label.topAnchor.constraint(equalTo: cell.topAnchor, constant: Metrics.rowPadY),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -Metrics.rowPadY),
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
        static let cellPadding: CGFloat = 6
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
            // 6 pt inside the stripe, as above and below a plate.
            keysStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26),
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
                slash.textColor = .quaternaryLabelColor
                keysStack.addArrangedSubview(slash)
            }
            let plates = HelpSheetController.plates(of: combo)
            for key in plates {
                keysStack.addArrangedSubview(makePlate(key, of: plates))
            }
        }
    }

    private func makePlate(_ text: String, of combo: [String]) -> NSView {
        KeycapView(text, combo: combo)
    }
}

/// Any form laid over the window as the help sheet is: the dimmed window, the
/// frosted glass plate with its own shadow, the same way in and out.
@MainActor
final class PanelSheet: NSObject {
    private static var shown: PanelSheet?
    private static let room: CGFloat = 48
    private static let radius: CGFloat = 32

    private let panel: PanelWindow
    private let plate: NSView
    /// The plate at rest.
    private let size: NSSize
    private let scrim: Scrim
    private weak var host: NSWindow?

    static var isFree: Bool { shown == nil }
    private var closers: [() -> Void] = []

    /// Runs `then` once the sheet that is up has gone, and after whatever it
    /// was closed to do; at once, on the next turn, when none is up.
    static func whenClosed(_ then: @escaping () -> Void) {
        guard let shown else { return DispatchQueue.main.async(execute: then) }
        shown.closers.append(then)
    }

    /// `onScrimClick` answers a click outside the plate; `nil` (the space
    /// sheets) leaves those clicks to nothing.
    static func present(_ content: NSView, over parent: NSWindow, onScrimClick: (() -> Void)? = nil) {
        guard shown == nil, let frameView = parent.contentView?.superview else { return }
        shown = PanelSheet(content, over: parent, in: frameView, onScrimClick: onScrimClick)
    }

    static func close() {
        let closers = shown?.closers ?? []
        shown?.leave()
        shown = nil
        closers.forEach { DispatchQueue.main.async(execute: $0) }
    }

    /// Puts the plate in front of its window again (a second «check for
    /// updates» while one panel is up).
    static func bringToFront() {
        shown?.panel.makeKeyAndOrderFront(nil)
    }

    private init(_ content: NSView, over parent: NSWindow, in frameView: NSView, onScrimClick: (() -> Void)?) {
        let size = content.fittingSize
        let plate = NSView(frame: NSRect(x: Self.room, y: Self.room, width: size.width, height: size.height))
        content.frame = plate.bounds
        // The bounds stay the plate's own while the frame is scaled.
        plate.autoresizesSubviews = false
        plate.addSubview(content)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: plate.bounds)
            glass.cornerRadius = Self.radius
            let frost = Frost(frame: plate.bounds)
            frost.radius = Self.radius
            plate.addSubview(frost, positioned: .below, relativeTo: nil)
            plate.addSubview(glass, positioned: .below, relativeTo: nil)
        }
        plate.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        plate.shadow = shadow
        // The shadow's margin is the panel's, not the scrim's: a click there
        // is a click outside too.
        let holder = Room(frame: plate.frame.insetBy(dx: -Self.room, dy: -Self.room))
        holder.wantsLayer = true
        holder.addSubview(plate)
        holder.plate = plate
        holder.onClickOutside = onScrimClick
        panel = PanelWindow(contentRect: holder.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.contentView = holder
        self.plate = plate
        self.size = size
        host = parent
        scrim = Scrim(frame: frameView.bounds)
        super.init()
        scrim.onClick = onScrimClick
        scrim.autoresizingMask = [.width, .height]
        scrim.alphaValue = 0
        frameView.addSubview(scrim)
        panel.setFrameOrigin(NSPoint(
            x: (parent.frame.midX - panel.frame.width / 2).rounded(),
            y: (parent.frame.midY - panel.frame.height / 2).rounded()
        ))
        pose(0)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        Glide.alpha(scrim, to: 1)
        Glide.value(self, "shown", from: 0, to: 1, law: Motion.normal.bouncy2, apply: { [weak self] in
            self?.pose($0)
        })
    }

    /// The plate is scaled by its frame over unchanged bounds, not by a layer
    /// transform: AppKit draws a field's focus ring in a layer of the window's
    /// own, where the view's geometry says, and knows nothing of transforms
    /// (owner 2026-12-22).
    private func pose(_ shown: CGFloat) {
        let scale = 0.9 + 0.1 * shown
        plate.frame = NSRect(
            x: Self.room + size.width * (1 - scale) / 2,
            y: Self.room + size.height * (1 - scale) / 2 - 8 * (1 - shown),
            width: size.width * scale, height: size.height * scale
        )
        plate.bounds = NSRect(origin: .zero, size: size)
        panel.alphaValue = min(max(shown * 1.6, 0), 1)
    }

    private func leave() {
        host?.makeKeyAndOrderFront(nil)
        panel.ignoresMouseEvents = true
        Glide.value(self, "shown", from: 1, to: 0, law: Motion.faster.eased, apply: { [self] in
            pose($0)
        }, done: { [self] in
            host?.removeChildWindow(panel)
            panel.orderOut(nil)
        })
        scrim.passes = true
        Glide.alpha(scrim, to: 0) { [scrim] in scrim.removeFromSuperview() }
    }
}

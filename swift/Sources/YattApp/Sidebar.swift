import AppKit
import YattFFIBindings
import YattUI

/// The optional sidebar (owner 2026-12-22): the spaces move into it from the
/// bar, with the notes library. Off until asked for: View menu, ⌃⌘S, or the
/// right click on the window's head.
enum SidebarPreference {
    static let key = "cherry.sidebar"
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static let width: CGFloat = 220
    static let minWidth: CGFloat = 180
    static let maxWidth: CGFloat = 300
}

/// What the library lists: the tasks with notes, or everything there is.
enum LibraryKind { case notes, archive }

/// One line of the library.
struct NoteEntry: Equatable {
    let spaceId: String
    let taskId: String
    let sectionId: String
    let title: String
    let snippet: String
    /// «Space · Column», and the parent's title for a subtask.
    let place: String
    var done = false
}

@MainActor
enum NotesIndex {
    /// Every note (or every task) of every space, in the board's order.
    static func all(_ store: BoardStore, kind: LibraryKind = .notes) -> [NoteEntry] {
        var result: [NoteEntry] = []
        for space in store.spaces {
            for column in space.columns {
                let rows = store.core.snapshot(column: column.id)
                for row in rows where row.hasNote || kind == .archive {
                    let words = (row.hasNote ? store.core.page(id: row.id) : [])
                        .filter { $0.kind != "image" }
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    var place = "\(space.name) · \(column.name)"
                    if let parent = row.parent, let above = rows.first(where: { $0.id == parent }) {
                        place += " · \(above.title)"
                    }
                    result.append(NoteEntry(
                        spaceId: space.id, taskId: row.taskId, sectionId: row.id,
                        title: row.title, snippet: words.joined(separator: " "), place: place, done: row.done
                    ))
                }
            }
        }
        return result
    }

    static func matching(_ entries: [NoteEntry], _ text: String?) -> [NoteEntry] {
        guard let needle = text, !needle.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.title, entry.snippet].contains { $0.range(of: needle, options: .caseInsensitive) != nil }
        }
    }
}

/// A source list: the notes, then the spaces, the settings at the foot.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Item: Equatable {
        case notes, archive, gap, addSpace
        case space(id: String)
    }

    private let store: BoardStore
    private let table = SidebarTable()
    private let settings = NSButton()
    private(set) var items: [Item] = []
    private var syncing = false

    var shownLibrary: LibraryKind? { didSet { reload() } }
    var onLibrary: ((LibraryKind) -> Void)?
    var onSpace: ((String) -> Void)?
    var onAddSpace: (() -> Void)?
    var onRenameSpace: ((String) -> Void)?
    var onSettings: (() -> Void)?

    init(store: BoardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .medium
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(L10n.Sidebar.title)
        table.menuForRow = { [weak self] row in self?.menu(for: row) }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table

        settings.title = L10n.Sidebar.settings
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settings.imagePosition = .imageLeading
        settings.isBordered = false
        settings.contentTintColor = .secondaryLabelColor
        settings.target = self
        settings.action = #selector(openSettings)

        for view in [scroll, settings] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: settings.topAnchor, constant: -Layout.toolbarSpacing),
            settings.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            settings.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        items = [.notes, .archive, .gap] + store.spaces.map { .space(id: $0.id) } + [.addSpace]
        syncing = true
        defer { syncing = false }
        table.reloadData()
        let selected: Item = switch shownLibrary {
        case .notes: .notes
        case .archive: .archive
        case nil: .space(id: store.currentSpace)
        }
        if let row = items.firstIndex(of: selected) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
    }

    @objc private func openSettings() { onSettings?() }

    private func menu(for row: Int) -> NSMenu? {
        guard items.indices.contains(row), case let .space(id) = items[row] else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionItem(L10n.Common.rename) { [weak self] in self?.onRenameSpace?(id) })
        // No delete here: its five seconds of undo live on the space's tab.
        return menu
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        items[row] == .gap ? 12 : 30
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        switch items[row] {
        case .gap: false
        case .notes, .archive, .space, .addSpace: true
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case .gap:
            return nil
        case .notes:
            return cell(L10n.Sidebar.notes, symbol: "note.text", tint: .secondaryLabelColor)
        case .archive:
            return cell(L10n.Sidebar.archive, symbol: "archivebox", tint: .secondaryLabelColor)
        case .addSpace:
            return cell(L10n.Space.new, symbol: "plus", tint: .tertiaryLabelColor, text: .secondaryLabelColor)
        case let .space(id):
            guard let space = store.spaces.first(where: { $0.id == id }) else { return nil }
            return cell(space.name, symbol: SpaceIcons.of(id), tint: SpacePalette.tint(space.color))
        }
    }

    private func cell(_ title: String, symbol: String, tint: NSColor, text: NSColor = .labelColor) -> NSTableCellView {
        let cell = NSTableCellView()
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = tint
        let label = NSTextField(labelWithString: title)
        label.textColor = text
        label.lineBreakMode = .byTruncatingTail
        for view in [image, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.imageView = image
        cell.textField = label
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, items.indices.contains(table.selectedRow) else { return }
        switch items[table.selectedRow] {
        case .gap: break
        case .notes: onLibrary?(.notes)
        case .archive: onLibrary?(.archive)
        case let .space(id): onSpace?(id)
        case .addSpace:
            // A command, not a place: the selection goes back.
            reload()
            onAddSpace?()
        }
    }
}

private final class SidebarTable: NSTableView {
    var menuForRow: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        menuForRow?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

/// The notes (or the whole archive) of every space, each with the task it
/// belongs to. Stands where the columns do; a click opens the task in the
/// pane, Esc goes back to the board.
@MainActor
final class LibraryView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let store: BoardStore
    let kind: LibraryKind
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private(set) var entries: [NoteEntry] = []
    var onOpen: ((NoteEntry) -> Void)?
    var onClose: (() -> Void)?

    override func cancelOperation(_ sender: Any?) { onClose?() }

    init(store: BoardStore, kind: LibraryKind) {
        self.store = store
        self.kind = kind
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 64
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel(kind == .notes ? L10n.Sidebar.notes : L10n.Sidebar.archive)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        // The window's footer (search, timer) floats over the list's end.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = 64
        empty.textColor = .secondaryLabelColor
        for view in [scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let next = NotesIndex.matching(NotesIndex.all(store, kind: kind), store.filterText)
        empty.stringValue = store.filterText != nil ? L10n.Sidebar.notesNothing
            : kind == .notes ? L10n.Sidebar.notesEmpty : L10n.Sidebar.archiveEmpty
        empty.isHidden = !next.isEmpty
        guard next != entries else { return }
        entries = next
        table.reloadData()
    }

    @objc private func clicked() {
        guard entries.indices.contains(table.clickedRow) else { return }
        onOpen?(entries[table.clickedRow])
    }

    func focusList() { window?.makeFirstResponder(table) }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let title = NSTextField(labelWithString: entry.done ? "✓ \(entry.title)" : entry.title)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let snippet = NSTextField(labelWithString: entry.snippet)
        snippet.textColor = .secondaryLabelColor
        let place = NSTextField(labelWithString: entry.place)
        place.textColor = .tertiaryLabelColor
        place.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for label in [title, snippet, place] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let stack = NSStackView(views: entry.snippet.isEmpty ? [title, place] : [title, snippet, place])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

extension MainWindowFactory.Scene {
    var sidebarShown: Bool { sidebar.map { !$0.item.isCollapsed } ?? false }

    /// The right click on the head, and the sidebar itself if it was on.
    func installSidebar(store: BoardStore, restore: Bool) {
        self.sidebarStore = store
        if restore, SidebarPreference.isOn, !FocusMode.isOn { addSidebar(collapsed: false) }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.headMenu(event) == true } ? nil : event
        }
        if let monitor { sidebarWatches.append(monitor) }
    }

    func toggleSidebar() {
        setSidebar(!sidebarShown)
    }

    func setSidebar(_ on: Bool) {
        if sidebar == nil {
            guard on else { return }
            addSidebar(collapsed: true)
        }
        sidebar?.item.animator().isCollapsed = !on
    }

    /// The focus mode is one bare column; the choice comes back after it.
    func followFocusMode() {
        if FocusMode.isOn {
            sidebar?.item.isCollapsed = true
        } else if SidebarPreference.isOn {
            setSidebar(true)
        }
    }

    func showLibrary(_ kind: LibraryKind) {
        board.showLibrary(kind) { [weak self] in self?.onOpenNote?($0) }
    }

    /// ⇧⌘A: the archive and back.
    func toggleArchive() {
        if board.library?.kind == .archive {
            board.showLibrary(nil)
        } else {
            showLibrary(.archive)
        }
    }

    private func addSidebar(collapsed: Bool) {
        guard let store = sidebarStore else { return }
        let list = SidebarViewController(store: store)
        list.onLibrary = { [weak self] in self?.showLibrary($0) }
        list.onSpace = { [weak self] id in
            self?.board.showLibrary(nil)
            self?.board.selectSpace(id)
        }
        list.onAddSpace = { [weak self] in self?.board.spaceTabs.onAdd?() }
        list.onRenameSpace = { [weak self] id in self?.board.spaceTabs.onRename?(id) }
        list.onSettings = {
            NSApp.sendAction(#selector(AppDelegate.showSettingsAction(_:)), to: nil, from: nil)
        }
        let item = NSSplitViewItem(sidebarWithViewController: list)
        item.minimumThickness = SidebarPreference.minWidth
        item.maximumThickness = SidebarPreference.maxWidth
        item.canCollapse = true
        item.canCollapseFromWindowResize = false
        item.isCollapsed = collapsed
        sidebar = (item, list)
        split.insertSplitViewItem(item, at: 0)

        list.shownLibrary = board.library?.kind
        board.onLibraryShown = { [weak list] kind in list?.shownLibrary = kind }
        board.onSpaceSign = { [weak list] in list?.reload() }
        sidebarWatches.append(NotificationCenter.default.addObserver(
            forName: BoardStore.spaceChanged, object: nil, queue: .main
        ) { [weak list] _ in MainActor.assumeIsolated { list?.reload() } })
        // The spaces stand in one place: the bar's tabs leave while the
        // sidebar is there, however it was opened or shut.
        sidebarWatches.append(item.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, change in
            let shut = change.newValue ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                self.board.tabScroller.isHidden = !shut
                if shut { self.board.showLibrary(nil) }
                if !FocusMode.isOn { SidebarPreference.isOn = !shut }
            }
        })
    }

    /// The right click on the window's head; a tab keeps its own menu.
    private func headMenu(_ event: NSEvent) -> Bool {
        guard event.window === window, !FocusMode.isOn,
              event.locationInWindow.y >= window.frame.height - Layout.titlebarHeight,
              let content = window.contentView, let head = content.superview
        else { return false }
        let tabs = board.spaceTabs
        if !board.tabScroller.isHidden,
           head.hitTest(event.locationInWindow)?.isDescendant(of: board.tabScroller) == true,
           tabs.tab(at: tabs.convert(event.locationInWindow, from: nil)) != nil {
            return false
        }
        let menu = NSMenu()
        menu.addItem(ActionItem(sidebarShown ? L10n.Sidebar.hide : L10n.Sidebar.show) { [weak self] in
            self?.toggleSidebar()
        })
        NSMenu.popUpContextMenu(menu, with: event, for: content)
        return true
    }
}

import AppKit
import YattFFIBindings
import YattUI

/// The optional sidebar (owner 2026-12-22): the spaces move into it from the
/// bar, with the archive. Off until asked for: View menu, ⌃⌘S, or the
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
    /// The rows as in Radian (owner 2026-12-22, his picture).
    static let row: CGFloat = 40
    static let plateInset: CGFloat = 8
    static let plateRadius: CGFloat = 12
}

/// One card of the archive: every task is a note (owner 2026-12-22).
struct NoteEntry: Equatable {
    let spaceId: String
    let taskId: String
    let sectionId: String
    let title: String
    let snippet: String
    /// «Space · Column», and the parent's title for a subtask.
    let place: String
    var done = false
    /// The first picture of the task, the card's cover.
    var cover: String?
}

@MainActor
enum NotesIndex {
    /// Every task of every space, in the board's order; a blank line that
    /// has nothing on its page is not a note.
    static func all(_ store: BoardStore) -> [NoteEntry] {
        var result: [NoteEntry] = []
        for space in store.spaces {
            for column in space.columns {
                let rows = store.core.snapshot(column: column.id)
                for row in rows where !row.title.isEmpty || row.hasNote || !row.images.isEmpty {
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
                        title: row.title, snippet: words.joined(separator: " "), place: place, done: row.done, cover: row.images.first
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

/// A source list: the archive, then the spaces, the settings at the foot.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Item: Equatable {
        case archive, gap, addSpace
        case space(id: String)
    }

    private let store: BoardStore
    private let table = SidebarTable()
    /// The settings at the foot: the same rows, never the chosen one.
    private let foot = SidebarTable()
    private(set) var items: [Item] = []
    private var syncing = false

    var archiveShown = false { didSet { reload() } }
    var onArchive: (() -> Void)?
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
        for (list, name) in [(table, L10n.Sidebar.title), (foot, L10n.Sidebar.settings)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
            column.resizingMask = .autoresizingMask
            list.addTableColumn(column)
            list.headerView = nil
            list.style = .plain
            list.backgroundColor = .clear
            list.intercellSpacing = NSSize(width: 0, height: 2)
            // The plates are ours: glass for the chosen row, ink on hover.
            list.selectionHighlightStyle = .none
            list.dataSource = self
            list.delegate = self
            list.allowsEmptySelection = true
            list.setAccessibilityLabel(name)
        }
        table.menuForRow = { [weak self] row in self?.menu(for: row) }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table

        for view in [scroll, foot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -Layout.toolbarSpacing),
            foot.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            foot.heightAnchor.constraint(equalToConstant: SidebarPreference.row + 2),
            foot.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Layout.toolbarSpacing),
        ])
        view = root
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        items = [.archive, .gap] + store.spaces.map { .space(id: $0.id) } + [.addSpace]
        syncing = true
        defer { syncing = false }
        table.reloadData()
        foot.reloadData()
        let selected: Item = archiveShown ? .archive : .space(id: store.currentSpace)
        if let row = items.firstIndex(of: selected) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        table.placePlate(animated: false)
    }

    private func menu(for row: Int) -> NSMenu? {
        guard items.indices.contains(row), case let .space(id) = items[row] else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionItem(L10n.Common.rename) { [weak self] in self?.onRenameSpace?(id) })
        // No delete here: its five seconds of undo live on the space's tab.
        return menu
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === foot ? 1 : items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarRow(hovers: tableView === foot || items[row] != .gap)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView === table && items[row] == .gap ? 12 : SidebarPreference.row
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === foot {
            // A command, not a place.
            onSettings?()
            return false
        }
        return switch items[row] {
        case .gap: false
        case .archive, .space, .addSpace: true
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === foot {
            return cell(L10n.Sidebar.settings, symbol: "gearshape", tint: .secondaryLabelColor)
        }
        switch items[row] {
        case .gap:
            return nil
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
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === table, !syncing { table.placePlate(animated: true) }
        guard notification.object as? NSTableView === table, !syncing, items.indices.contains(table.selectedRow) else { return }
        switch items[table.selectedRow] {
        case .gap: break
        case .archive: onArchive?()
        case let .space(id): onSpace?(id)
        case .addSpace:
            // A command, not a place: the selection goes back.
            reload()
            onAddSpace?()
        }
    }
}

/// One glass plate lies under the chosen row and travels to the next one.
private final class SidebarTable: NSTableView {
    var menuForRow: ((Int) -> NSMenu?)?
    private var plate: NSView?

    func placePlate(animated: Bool) {
        guard selectedRow >= 0 else {
            plate?.isHidden = true
            return
        }
        let target = rect(ofRow: selectedRow).insetBy(dx: SidebarPreference.plateInset, dy: 0)
        let glass = plate ?? {
            let glass = NSGlassEffectView()
            glass.cornerRadius = SidebarPreference.plateRadius
            plate = glass
            return glass
        }()
        let from = glass.frame.minY
        let travel = animated && glass.superview === self && !glass.isHidden && from != target.minY
        addSubview(glass, positioned: .below, relativeTo: nil)
        glass.isHidden = false
        glass.frame = target
        guard travel else { return }
        glass.frame.origin.y = from
        Glide.value(glass, "y", from: from, to: target.minY, law: PointSpring(spring: Motion.normal.eased)) {
            [weak glass] in glass?.frame.origin.y = $0
        }
    }

    override func layout() {
        super.layout()
        if let plate, selectedRow >= 0 {
            plate.frame.size.width = bounds.width - 2 * SidebarPreference.plateInset
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuForRow?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

/// The hover: an even translucent plate, the chosen row's shape.
private final class SidebarRow: NSTableRowView {
    private let hovers: Bool
    private let ink = NSView()

    init(hovers: Bool) {
        self.hovers = hovers
        super.init(frame: .zero)
        ink.wantsLayer = true
        ink.layer?.cornerRadius = SidebarPreference.plateRadius
        ink.layer?.cornerCurve = .continuous
        ink.alphaValue = 0
        addSubview(ink, positioned: .below, relativeTo: nil)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        ink.frame = bounds.insetBy(dx: SidebarPreference.plateInset, dy: 0)
    }

    override func mouseEntered(with event: NSEvent) {
        guard hovers, !isSelected else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ink.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
        Glide.alpha(ink, to: 1, law: Motion.faster.eased)
    }

    override func mouseExited(with event: NSEvent) { Glide.alpha(ink, to: 0, law: Motion.fast.eased) }

    override var isSelected: Bool { didSet { if isSelected { ink.alphaValue = 0 } } }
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
        closeArchivePopup()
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

    /// With the sidebar the archive is a page of its own; with the tabs it
    /// is a popup over the board (owner 2026-12-22).
    func showArchive() {
        let open: (NoteEntry) -> Void = { [weak self] in self?.onOpenNote?($0) }
        if sidebarShown {
            closeArchivePopup()
            board.showLibrary(true, open: open)
        } else if archivePopup == nil, let head = window.contentView?.superview {
            board.flushPendingEdits()
            let popup = ArchivePopup(store: board.store)
            popup.library.onOpen = { [weak self] note in
                self?.closeArchivePopup()
                open(note)
            }
            popup.onClose = { [weak self] in self?.closeArchivePopup() }
            popup.present(in: head)
            archivePopup = popup
        }
    }

    func closeArchivePopup() {
        archivePopup?.removeFromSuperview()
        archivePopup = nil
    }

    func closeArchive() {
        closeArchivePopup()
        board.showLibrary(false)
    }

    /// ⇧⌘A: the archive and back.
    func toggleArchive() {
        if archivePopup != nil || board.library != nil {
            closeArchive()
        } else {
            showArchive()
        }
    }

    private func addSidebar(collapsed: Bool) {
        guard let store = sidebarStore else { return }
        let list = SidebarViewController(store: store)
        list.onArchive = { [weak self] in self?.showArchive() }
        list.onSpace = { [weak self] id in
            self?.board.showLibrary(false)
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

        list.archiveShown = board.library != nil
        board.onLibraryShown = { [weak list] shown in list?.archiveShown = shown }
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
                if shut { self.board.showLibrary(false) }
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

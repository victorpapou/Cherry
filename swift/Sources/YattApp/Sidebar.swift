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
    static let row: CGFloat = 30
    static let gap: CGFloat = 2
    static let plateInset: CGFloat = 8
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
                        title: row.title, snippet: snippet(words), place: place, done: row.done, cover: row.images.first
                    ))
                }
            }
        }
        return result
    }

    /// A markdown checklist line, as an agent or a paste leaves it.
    static func checkItem(_ line: String) -> (done: Bool, text: Substring)? {
        for (mark, done) in [("- [ ]", false), ("- [x]", true), ("- [X]", true)] where line.hasPrefix(mark) {
            return (done, line.dropFirst(mark.count).drop { $0 == " " })
        }
        return nil
    }

    /// Prose runs on; a list item, a heading or a table's row keeps a line of
    /// its own.
    static func snippet(_ blocks: [String]) -> String {
        var result = ""
        var listed = false
        for line in blocks.flatMap({ $0.components(separatedBy: .newlines) }) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let item = ["- ", "## ", "|"].contains { line.hasPrefix($0) }
                || line.range(of: "^[0-9]+\\. ", options: .regularExpression) != nil
            if !result.isEmpty { result += item || listed ? "\n" : " " }
            result += line
            listed = item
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
    /// A right click on a space: its own menu, hung on the row.
    var onSpaceMenu: ((String, NSView) -> Void)?
    var isDoomed: (String) -> Bool = { _ in false }
    var onRevive: ((String) -> Void)?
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
            // The gap between the plates is inside each row's own height.
            list.intercellSpacing = .zero
            // The plates are ours: glass for the chosen row, ink on hover.
            list.selectionHighlightStyle = .none
            list.dataSource = self
            list.delegate = self
            list.allowsEmptySelection = true
            list.setAccessibilityLabel(name)
        }
        table.onRightClick = { [weak self] row in self?.openMenu(row) }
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
            foot.heightAnchor.constraint(equalToConstant: SidebarPreference.row + SidebarPreference.gap),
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
        // Lent to «New space», it stays put: a space just made stands there.
        if !table.lent { table.placePlate(animated: false) }
    }

    private func openMenu(_ row: Int) {
        guard items.indices.contains(row), case let .space(id) = items[row], !isDoomed(id),
              let anchor = table.rowView(atRow: row, makeIfNecessary: false)
        else { return }
        onSpaceMenu?(id, anchor)
    }

    /// What the open menu tries on; with neither, a pick has landed.
    func preview(_ id: String, color: UInt8?, icon: String?) {
        guard color != nil || icon != nil else { return reload() }
        guard let row = items.firstIndex(of: .space(id: id)),
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              let badge = cell.sign as? BadgeView
        else { return }
        if let color { badge.tint = SpacePalette.color(color) }
        if let icon { badge.icon = icon }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === foot ? 1 : items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarRow(hovers: tableView === foot || items[row] != .gap)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView === table && items[row] == .gap ? 12 : SidebarPreference.row + SidebarPreference.gap
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === foot {
            // A command, not a place.
            onSettings?()
            return false
        }
        switch items[row] {
        case .gap: return false
        case .archive, .space: return true
        case .addSpace:
            // A command, not a place: the plate rides to it and comes back
            // when its sheet goes (owner 2026-12-22). The sheet comes up once
            // the click is over, not inside the table's tracking of it.
            guard !self.table.lent else { return false }
            self.table.lent = true
            self.table.placePlate(animated: true)
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.onAddSpace?()
                    PanelSheet.whenClosed { [weak self] in
                        self?.table.lent = false
                        self?.table.placePlate(animated: true)
                    }
                }
            }
            return false
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === foot {
            return SidebarCell(L10n.Sidebar.settings, symbol: "gearshape")
        }
        switch items[row] {
        case .gap:
            return nil
        case .archive:
            return SidebarCell(L10n.Sidebar.archive, symbol: "archivebox")
        case .addSpace:
            return SidebarCell(L10n.Space.new, symbol: "plus")
        case let .space(id):
            guard let space = store.spaces.first(where: { $0.id == id }) else { return nil }
            let badge = BadgeView()
            badge.icon = SpaceIcons.of(id)
            badge.tint = SpacePalette.color(space.color)
            let cell = SidebarCell(space.name, sign: badge)
            // On its way out: a click takes it back, as on its tab.
            cell.alphaValue = isDoomed(id) ? 0.35 : 1
            if !isDoomed(id) {
                cell.onMore = { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    self.openMenu(self.table.row(for: cell))
                }
            }
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === table, !syncing { table.placePlate(animated: true) }
        guard notification.object as? NSTableView === table, !syncing, items.indices.contains(table.selectedRow) else { return }
        switch items[table.selectedRow] {
        case .gap: break
        case .archive: onArchive?()
        case let .space(id):
            if isDoomed(id) {
                onRevive?(id)
            } else {
                onSpace?(id)
            }
        case .addSpace: break
        }
    }
}

/// One glass plate lies under the chosen row and travels to the next one.
private final class SidebarTable: NSTableView {
    var onRightClick: ((Int) -> Void)?
    private var plate: TabPlate?

    /// The plate stands on the last row, «New space», while its sheet is up.
    var lent = false

    /// Where the ride under way is bound.
    private var bound: CGFloat?

    private var plateRow: Int { lent ? numberOfRows - 1 : selectedRow }

    func placePlate(animated: Bool) {
        guard plateRow >= 0 else {
            plate?.isHidden = true
            return
        }
        let target = rect(ofRow: plateRow)
            .insetBy(dx: SidebarPreference.plateInset, dy: SidebarPreference.gap / 2)
        let glass = plate ?? {
            let glass = TabPlate()
            // Only a picture here: the row over it takes every click.
            glass.passes = true
            plate = glass
            return glass
        }()
        let from = glass.frame.minY
        let travel = animated && glass.superview === self && !glass.isHidden && from != target.minY
        addSubview(glass, positioned: .below, relativeTo: nil)
        glass.isHidden = false
        // Laid out again on the way there (a space switch reloads the list
        // right after the click): the ride goes on.
        if bound == target.minY, Glide.isMovingY(glass) {
            glass.frame = NSRect(x: target.minX, y: from, width: target.width, height: target.height)
            return
        }
        // A ride bound elsewhere would carry it off again.
        Glide.stop(glass, "y")
        glass.frame = target
        guard travel else { return }
        bound = target.minY
        glass.frame.origin.y = from
        Glide.value(glass, "y", from: from, to: target.minY, law: PointSpring(spring: Motion.normal.eased)) {
            [weak glass] in glass?.frame.origin.y = $0
        }
    }

    override func layout() {
        super.layout()
        if let plate, plateRow >= 0 {
            plate.frame.size.width = bounds.width - 2 * SidebarPreference.plateInset
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        super.mouseDown(with: event)
    }
}

/// A header tab laid flat: the sign in the плашка's seat, the name at 13 pt,
/// quiet until it is chosen or under the mouse.
private final class SidebarCell: NSTableCellView {
    let sign: NSView
    private let title: NSTextField

    var lit = false { didSet { paint() } }

    /// The header tab's «⋯», on a space's row: after the same pause under the
    /// mouse, opening the same menu (owner 2026-12-22).
    private(set) var more: DotsButton?
    var onMore: (() -> Void)? { didSet { addMore() } }
    var hovered = false { didSet { if hovered != oldValue { hoverChanged() } } }
    private var dotsShown = false
    private var dwell: DispatchWorkItem?
    private var room: NSLayoutConstraint?

    private func addMore() {
        guard more == nil, onMore != nil else { return }
        let dots = DotsButton()
        dots.target = self
        dots.action = #selector(showMore)
        dots.alphaValue = 0
        dots.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dots)
        more = dots
        // Concentric with the plate's round end.
        let side: CGFloat = 22
        let inset = SidebarPreference.plateInset + (SidebarPreference.row - side) / 2
        NSLayoutConstraint.activate([
            dots.widthAnchor.constraint(equalToConstant: side),
            dots.heightAnchor.constraint(equalToConstant: side),
            dots.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            dots.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        room = title.trailingAnchor.constraint(lessThanOrEqualTo: dots.leadingAnchor)
    }

    @objc private func showMore() { onMore?() }

    private func hoverChanged() {
        dwell?.cancel()
        dwell = nil
        guard hovered else {
            more?.dropFill()
            return showDots(false)
        }
        guard more != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.showDots(true) }
        }
        dwell = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DotsButton.dwell, execute: work)
    }

    private func showDots(_ on: Bool) {
        guard let more, on != dotsShown else { return }
        dotsShown = on
        room?.isActive = on
        Glide.alpha(more, to: on ? 1 : 0, law: Motion.faster.eased)
    }

    /// Unseen dots take no click: it is the row's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === more && !dotsShown ? self : hit
    }
    /// The sign's middle from the row's left edge.
    private var middle: NSLayoutConstraint?

    init(_ name: String, sign: NSView) {
        self.sign = sign
        title = NSTextField(labelWithString: name)
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 13)
        title.textColor = Palette.textPrimary
        title.lineBreakMode = .byTruncatingTail
        for view in [sign, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = title
        let edge = SidebarPreference.plateInset + 8
        let middle = sign.centerXAnchor.constraint(equalTo: leadingAnchor, constant: edge + 10)
        self.middle = middle
        NSLayoutConstraint.activate([
            middle,
            sign.centerYAnchor.constraint(equalTo: centerYAnchor),
            sign.widthAnchor.constraint(equalToConstant: 21),
            sign.heightAnchor.constraint(equalToConstant: 17),
            // The label's own 2 pt make it the tab's 6 from the sign.
            title.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -edge),
            title.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
        ])
        paint()
    }

    convenience init(_ name: String, symbol: String) {
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = Palette.textPrimary
        image.imageScaling = .scaleNone
        self.init(name, sign: image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The signs stand under the red light's middle (owner 2026-12-22).
    override func layout() {
        if let button = window?.standardWindowButton(.closeButton), !button.isHiddenOrHasHiddenAncestor {
            let x = convert(button.bounds, from: button).midX
            // In full screen the light is elsewhere; the sign stays put.
            if (20 ... 34).contains(x), middle?.constant != x { middle?.constant = x }
        }
        super.layout()
    }

    private func paint() {
        title.alphaValue = lit ? 1 : 0.6
        sign.alphaValue = lit ? 1 : (sign is BadgeView ? 0.9 : 0.6)
    }
}

/// The hover: the header tab's soft capsule.
private final class SidebarRow: NSTableRowView {
    private let hovers: Bool
    private let fill = HoverFill(alpha: 0.07)
    private var hovered = false { didSet { paint() } }

    init(hovers: Bool) {
        self.hovers = hovers
        super.init(frame: .zero)
        addSubview(fill, positioned: .below, relativeTo: nil)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        fill.frame = bounds.insetBy(dx: SidebarPreference.plateInset, dy: SidebarPreference.gap / 2)
    }

    override func mouseEntered(with event: NSEvent) { hovered = hovers }

    override func mouseExited(with event: NSEvent) { hovered = false }

    override var isSelected: Bool { didSet { paint() } }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        paint()
    }

    private func paint() {
        fill.show(hovered && !isSelected)
        subviews.compactMap { $0 as? SidebarCell }.forEach {
            $0.lit = hovered || isSelected
            $0.hovered = hovered
        }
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

    /// The sidebar's row opens the archive as a page of its own.
    func showArchivePage() {
        closeArchivePopup()
        board.showLibrary(true) { [weak self] in self?.onOpenNote?($0) }
    }

    /// Everywhere else it comes in the palette's window (owner 2026-12-22).
    func showArchiveWindow() {
        guard archivePopup == nil else { return }
        board.flushPendingEdits()
        let popup = ArchiveWindow(store: board.store)
        popup.library.onOpen = { [weak self] note in
            self?.closeArchivePopup()
            self?.onOpenNote?(note)
        }
        popup.onClose = { [weak self] in
            self?.archivePopup = nil
            self?.archiveShutAt = ProcessInfo.processInfo.systemUptime
        }
        archivePopup = popup
        popup.present(over: window)
    }

    func closeArchivePopup() { archivePopup?.close() }

    func closeArchive() {
        closeArchivePopup()
        board.showLibrary(false)
    }

    /// ⇧⌘A: the archive and back.
    func toggleArchive() {
        if archivePopup != nil || board.library != nil {
            closeArchive()
        } else {
            showArchiveWindow()
        }
    }

    /// The bar's button. Its own press already shut an open window by taking
    /// the keys: that press must not open it again.
    func pressArchive() {
        guard !FocusMode.isOn, ProcessInfo.processInfo.systemUptime - archiveShutAt > 0.4 else { return }
        toggleArchive()
    }

    private func addSidebar(collapsed: Bool) {
        guard let store = sidebarStore else { return }
        let list = SidebarViewController(store: store)
        list.onArchive = { [weak self] in self?.showArchivePage() }
        list.onSpace = { [weak self] id in
            self?.board.showLibrary(false)
            self?.board.selectSpace(id)
        }
        list.onAddSpace = { [weak self] in self?.board.spaceTabs.onAdd?() }
        list.onSpaceMenu = { [weak self, weak list] id, anchor in
            self?.board.spaceTabs.openMenu(id, at: anchor) { color, icon in
                list?.preview(id, color: color, icon: icon)
            }
        }
        list.isDoomed = { [weak self] id in self?.board.spaceTabs.isDoomed(id) ?? false }
        list.onRevive = { [weak self] id in self?.board.spaceTabs.revive(id) }
        board.spaceTabs.onDoom = { [weak list] in list?.reload() }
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
                self.board.raised = !shut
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
        // A column's header standing in this row keeps its own menu.
        if sequence(first: head.hitTest(event.locationInWindow), next: { $0?.superview })
            .contains(where: { $0?.menu != nil }) {
            return false
        }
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

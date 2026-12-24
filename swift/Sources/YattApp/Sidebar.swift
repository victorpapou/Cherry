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
    /// The signs' middle from the row's left edge.
    static let signRest = plateInset + 18
    static let signWidth: CGFloat = 21

    /// Under the red light's middle; `nil` where there is no light to follow.
    @MainActor
    static func signAt(in cell: NSView) -> CGFloat? {
        guard let button = cell.window?.standardWindowButton(.closeButton), !button.isHiddenOrHasHiddenAncestor
        else { return nil }
        let x = cell.convert(button.bounds, from: button).midX
        // In full screen the light is elsewhere; the sign stays put.
        return (20 ... 34).contains(x) ? x : nil
    }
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
    /// Something is written on its page.
    var noted = false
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
                    let words = (row.hasNote ? store.core.page(id: row.taskId) : [])
                        .filter { $0.kind != "image" }
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    var place = "\(space.name) · \(column.name)"
                    if let parent = row.parent, let above = rows.first(where: { $0.id == parent }) {
                        place += " · \(above.title)"
                    }
                    result.append(NoteEntry(
                        spaceId: space.id, taskId: row.taskId, sectionId: row.id,
                        title: row.title, snippet: snippet(words), place: place, done: row.done, cover: row.images.first,
                        noted: row.hasNote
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

/// The archive, the spaces and «New space», the settings at the foot: the
/// header's own strip of tabs, laid down (owner 2026-12-24: «один в один»).
@MainActor
final class SidebarViewController: NSViewController {
    private let store: BoardStore
    private var list: SpaceTabs!
    private let foot = FootButton()
    private var holding = false
    /// The plate stands on «New space» while its sheet is up.
    private var lent = false

    var archiveShown = false { didSet { reload() } }
    var onArchive: (() -> Void)?
    var onSpace: ((String) -> Void)?
    var onAddSpace: (() -> Void)?
    func followSpaces() {
        guard isViewLoaded, list.spaceIds != [SpaceTabs.archiveRow] + store.spaces.map(\.id) + [SpaceTabs.addRow]
        else { return }
        reload()
    }

    /// The header's tabs, which the rows mirror.
    weak var tabs: SpaceTabs?
    /// The space row under a point of the window, with its frame there.
    func spaceRow(at point: NSPoint) -> (id: String, frame: NSRect)? {
        guard isViewLoaded, !view.isHiddenOrHasHiddenAncestor else { return nil }
        return list.tab(at: point)
    }

    var isCarrying: Bool { isViewLoaded && list.isCarrying }

    /// The ring a carried task paints round the row it would land in.
    func mark(_ id: String?) {
        guard isViewLoaded else { return }
        list.highlight(id)
    }

    /// A space carried to another place in the list.
    var onMoveSpace: ((String, Int) -> Void)?
    var onSettings: (() -> Void)?

    init(store: BoardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        list = SpaceTabs(vertical: true, mirroring: tabs)
        list.setAccessibilityLabel(L10n.Sidebar.title)
        list.onSelect = { [weak self] in self?.pick($0) }
        list.onMove = { [weak self] id, index in self?.onMoveSpace?(id, index) }
        let scroll = TabScroller(list, pinned: false)
        foot.onClick = { [weak self] in self?.onSettings?() }
        for view in [scroll, foot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            // The scroller keeps its spill of clear room round the rows.
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: -TabScroller.spill),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -Layout.toolbarSpacing + TabScroller.spill),
            foot.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: SidebarPreference.plateInset),
            foot.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -SidebarPreference.plateInset),
            foot.heightAnchor.constraint(equalToConstant: SidebarPreference.row),
            foot.bottomAnchor.constraint(
                equalTo: root.bottomAnchor, constant: -Layout.toolbarSpacing - SidebarPreference.gap / 2
            ),
        ])
        view = root
        reload()
    }

    /// Leaving the archive for a space takes two steps, the page shutting and
    /// the space changing. The list is read once both are done: in between,
    /// the old space stands open, and the plate was sent back to it and then
    /// jumped (owner 2026-12-24).
    private func picking(_ go: () -> Void) {
        holding = true
        go()
        holding = false
        reload()
    }

    func reload() {
        guard isViewLoaded, !holding else { return }
        // A row in hand keeps the list as it is until it lands.
        guard !list.isCarrying else { return }
        list.show(store.spaces, current: lent ? SpaceTabs.addRow : archiveShown ? SpaceTabs.archiveRow : store.currentSpace)
    }

    private func pick(_ id: String) {
        switch id {
        case SpaceTabs.archiveRow: onArchive?()
        case SpaceTabs.addRow:
            // A command, not a place: the plate rides to it and comes back
            // when its sheet goes (owner 2026-12-22).
            guard !lent else { return }
            lent = true
            reload()
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.onAddSpace?()
                    PanelSheet.whenClosed { [weak self] in
                        self?.lent = false
                        self?.reload()
                    }
                }
            }
        default: picking { onSpace?(id) }
        }
    }
}

/// «Settings»: the same button and face as a row above, never the chosen one.
private final class FootButton: NSView {
    var onClick: (() -> Void)?
    private let button = TabButton(title: "", target: nil, action: nil)
    private let face = TabFace(symbol: "gearshape", name: L10n.Sidebar.settings)

    init() {
        super.init(frame: .zero)
        button.isBordered = false
        button.target = self
        button.action = #selector(click)
        button.setAccessibilityLabel(L10n.Sidebar.settings)
        button.addSubview(face)
        addSubview(button)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        button.frame = bounds
        face.rowSign = SidebarPreference.signAt(in: self).map { $0 - SidebarPreference.plateInset }
            ?? SidebarPreference.signRest - SidebarPreference.plateInset
        face.frame = button.bounds
    }

    override func mouseEntered(with event: NSEvent) { paint(true) }
    override func mouseExited(with event: NSEvent) { paint(false) }

    private func paint(_ on: Bool) {
        button.showsFill = on
        face.isHovered = on
    }

    @objc private func click() { onClick?() }
}

/// A section's name, as a system source list writes it; it starts where the
/// signs under it do.
final class SidebarTitle: NSTableCellView {
    /// The words' line and 8 under it, to the first plate.
    static let height: CGFloat = 22
    private static let line: CGFloat = 14
    private let label: NSTextField
    private var signAt = SidebarPreference.signRest

    init(_ text: String) {
        label = designLabel(
            text, size: 11, lineHeight: Self.line, weight: .semibold, color: .secondaryLabelColor,
            dropsCellPadding: true
        )
        super.init(frame: .zero)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        signAt = SidebarPreference.signAt(in: self) ?? signAt
        let left = signAt - SidebarPreference.signWidth / 2
        label.frame = NSRect(
            x: left, y: isFlipped ? 0 : bounds.height - Self.line,
            width: max(0, bounds.width - left - SidebarPreference.plateInset), height: Self.line
        )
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
        board.showLibrary(
            true, open: { [weak self] in self?.onOpenNote?($0) },
            openWindow: { [weak self] in self?.onOpenNoteWindow?($0) }
        )
    }

    /// Everywhere else it comes in the palette's window (owner 2026-12-22).
    func showArchiveWindow() {
        guard archivePopup == nil else { return }
        board.flushPendingEdits()
        let popup = ArchiveWindow(store: board.store, palette: palette)
        popup.library.onOpen = { [weak self] note in
            self?.closeArchivePopup()
            self?.onOpenNote?(note)
        }
        popup.library.onOpenWindow = { [weak self] note in
            self?.closeArchivePopup()
            self?.onOpenNoteWindow?(note)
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

    /// One rule (owner 2026-12-23: «их 2. нахуя их 2»): the bar's button
    /// stands only while the sidebar, with its own row, is away and the
    /// archive is not open.
    var archiveButtonShown: Bool { !sidebarShown && archivePopup == nil && board.library == nil }

    func dressArchiveButton() {
        guard let button = archiveButton else { return }
        let shown = archiveButtonShown
        // Only a faded button leaves the bar: the bar's own holder would keep
        // its sign and take the clicks meant for the header under it.
        let settle = { [weak self, weak button] in
            guard let self else { return }
            button?.isHidden = !archiveButtonShown
            archiveItem?.isHidden = !archiveButtonShown
        }
        guard window.isVisible else {
            Glide.stop(button, "alpha")
            button.alphaValue = shown ? 1 : 0
            return settle()
        }
        if shown {
            archiveItem?.isHidden = false
            button.isHidden = false
        }
        Glide.alpha(button, to: shown ? 1 : 0, law: Motion.slow.eased, done: settle)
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
        list.tabs = board.spaceTabs
        board.spaceTabs.rowAt = { [weak self, weak list] point in
            self?.sidebarShown == true ? list?.spaceRow(at: point) : nil
        }
        board.spaceTabs.rowMark = { [weak list] in list?.mark($0) }
        // One order for the header's tabs and these rows, whoever moved.
        let keep = board.spaceTabs.onMove
        board.spaceTabs.onMove = { [weak list] id, index in
            keep?(id, index)
            list?.reload()
        }
        list.onMoveSpace = { [weak self] id, index in
            guard let self else { return }
            board.spaceTabs.onMove?(id, index)
            board.spaceTabs.show(board.store.spaces, current: board.store.currentSpace)
        }
        // The row plays the countdown itself; only a space gone is a new list.
        board.spaceTabs.onDoom = { [weak list] in list?.followSpaces() }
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
        board.onLibraryShown = { [weak self, weak list] shown in
            list?.archiveShown = shown
            self?.dressArchiveButton()
        }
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
                self.dressArchiveButton()
                if !FocusMode.isOn { SidebarPreference.isOn = !shut }
            }
        })
    }

    /// The right click where the spaces stand, the sidebar or the bar; a
    /// space keeps its own menu (owner 2026-12-23).
    private func headMenu(_ event: NSEvent) -> Bool {
        guard event.window === window, takesPlaceMenu(at: event.locationInWindow), let content = window.contentView
        else { return false }
        NSMenu.popUpContextMenu(placeMenu(), with: event, for: content)
        return true
    }

    func takesPlaceMenu(at point: NSPoint) -> Bool {
        guard !FocusMode.isOn, let head = window.contentView?.superview else { return false }
        if sidebarShown {
            guard let list = sidebar?.list, list.view.bounds.contains(list.view.convert(point, from: nil)) else { return false }
            // A row in hand: the right click drops it back.
            return !list.isCarrying && list.spaceRow(at: point) == nil
        }
        guard point.y >= window.frame.height - Layout.titlebarHeight else { return false }
        let hit = head.hitTest(head.convert(point, from: nil))
        // A column's header standing in this row keeps its own menu.
        if sequence(first: hit, next: { $0?.superview }).contains(where: { $0?.menu != nil }) { return false }
        return !(hit?.isDescendant(of: board.tabScroller) == true && board.spaceTabs.hasTab(at: point))
    }

    /// «Положение спейсов»: the bar or the sidebar, the present one ticked.
    func placeMenu() -> NSMenu {
        let places = NSMenu()
        for (title, left) in [(L10n.Sidebar.placeTop, false), (L10n.Sidebar.placeLeft, true)] {
            let item = ActionItem(title) { [weak self] in
                guard let self, sidebarShown != left else { return }
                setSidebar(left)
            }
            item.state = sidebarShown == left ? .on : .off
            places.addItem(item)
        }
        let menu = NSMenu()
        let item = NSMenuItem(title: L10n.Sidebar.place, action: nil, keyEquivalent: "")
        item.submenu = places
        menu.addItem(item)
        return menu
    }
}

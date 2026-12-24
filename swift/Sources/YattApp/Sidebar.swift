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

/// A source list: the archive, then the spaces, the settings at the foot.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Item: Equatable {
        case archive, gap, spacesTitle, addSpace
        case space(id: String)
    }

    private let store: BoardStore
    private let table = SidebarTable()
    /// The settings at the foot: the same rows, never the chosen one.
    private let foot = SidebarTable()
    private(set) var items: [Item] = []
    private var syncing = false

    private var holding = false
    var archiveShown = false { didSet { reload() } }
    var onArchive: (() -> Void)?
    var onSpace: ((String) -> Void)?
    var onAddSpace: (() -> Void)?
    func followSpaces() {
        let shown = items.compactMap { item -> String? in if case let .space(id) = item { id } else { nil } }
        if shown != store.spaces.map(\.id) { reload() }
    }

    /// The header's tabs, which the rows mirror.
    weak var tabs: SpaceTabs?
    /// The space row under a point of the window, with its frame there.
    func spaceRow(at point: NSPoint) -> (id: String, frame: NSRect)? {
        guard isViewLoaded, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let local = table.convert(point, from: nil)
        let row = table.row(at: local)
        guard table.visibleRect.contains(local), items.indices.contains(row), case let .space(id) = items[row],
              !isDoomed(id) else { return nil }
        return (id, table.convert(table.rect(ofRow: row), to: nil))
    }

    var isCarrying: Bool { table.busy }

    /// The ring a carried task paints round the row it would land in.
    func mark(_ id: String?) {
        guard isViewLoaded else { return }
        for (row, item) in items.enumerated() {
            guard case let .space(own) = item,
                  let view = table.rowView(atRow: row, makeIfNecessary: false) as? SidebarRow else { continue }
            view.ring.color = tabs?.ringColor(for: own) ?? Palette.accent
            view.ring.show(own == id)
        }
    }

    /// A space carried to another place in the list.
    var onMoveSpace: ((String, Int) -> Void)?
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
        table.canCarry = { [weak self] row in
            guard let self, items.indices.contains(row), case let .space(id) = items[row] else { return false }
            return !isDoomed(id)
        }
        table.onCarried = { [weak self] from, to in
            guard let self, store.spaces.indices.contains(from) else { return }
            onMoveSpace?(store.spaces[from].id, to)
        }
        table.onLanded = { [weak self] in self?.reload() }
        let scroll = SoftScrollView()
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
        guard !table.busy else { return }
        items = [.archive, .gap, .spacesTitle] + store.spaces.map { .space(id: $0.id) } + [.addSpace]
        syncing = true
        defer { syncing = false }
        let spaceRows = items.indices.filter { if case .space = items[$0] { true } else { false } }
        table.carriable = spaceRows.first.map { $0..<$0 + spaceRows.count } ?? 0..<0
        table.reloadData()
        foot.reloadData()
        let selected: Item = archiveShown ? .archive : .space(id: store.currentSpace)
        if let row = items.firstIndex(of: selected) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        // Lent to «New space», it stays put: a space just made stands there.
        // By a key or a menu too, the plate rides to its row.
        if !table.lent { table.placePlate(animated: true) }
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
              let face = (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell)?.face
        else { return }
        if let color { face.tintPlate(color) }
        if let icon { face.plateIcon(icon) }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === foot ? 1 : items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarRow(hovers: tableView === foot || ![.gap, .spacesTitle].contains(items[row]))
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard tableView === table else { return SidebarPreference.row + SidebarPreference.gap }
        switch items[row] {
        case .gap: return 12
        case .spacesTitle: return SidebarTitle.height
        default: return SidebarPreference.row + SidebarPreference.gap
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === foot {
            // A command, not a place.
            onSettings?()
            return false
        }
        switch items[row] {
        case .gap, .spacesTitle: return false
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
        case .spacesTitle:
            return SidebarTitle(L10n.Sidebar.spaces)
        case .archive:
            return SidebarCell(L10n.Sidebar.archive, symbol: "archivebox")
        case .addSpace:
            return SidebarCell(L10n.Space.new, symbol: "plus")
        case let .space(id):
            guard let space = store.spaces.first(where: { $0.id == id }) else { return nil }
            let face = TabFace()
            let cell = SidebarCell(face: face)
            face.show(tabs?.title(of: space) ?? space.name, Palette.textSecondary)
            face.tintPlate(space.color)
            face.plateIcon(SpaceIcons.of(id))
            face.onMore = { [weak self, weak cell] in
                guard let self, let cell else { return }
                self.openMenu(self.table.row(for: cell))
            }
            cell.setAccessibilityLabel(space.name)
            // A click on a row on its way out takes it back, as on its tab.
            tabs?.mirror(face, of: id)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === table, !syncing { table.placePlate(animated: true) }
        guard notification.object as? NSTableView === table, !syncing, items.indices.contains(table.selectedRow) else { return }
        switch items[table.selectedRow] {
        case .gap, .spacesTitle: break
        case .archive: onArchive?()
        case let .space(id):
            if isDoomed(id) {
                onRevive?(id)
            } else {
                picking { onSpace?(id) }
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

    // MARK: Carrying a space, as a tab is carried along the header

    /// The rows that may be carried, one after another.
    var carriable = 0..<0
    var canCarry: (Int) -> Bool = { _ in true }
    /// Told the place among the carriable rows left and the one taken.
    var onCarried: ((Int, Int) -> Void)?
    /// The rows stand where they belong again.
    var onLanded: (() -> Void)?

    private struct Pull {
        let row: Int
        let start: CGFloat
        var to: Int
        var moving = false
        var views: [NSTableRowView] = []
    }

    private var pull: Pull?
    private var landing: [NSTableRowView]?
    private var landingCount = 0
    /// A row is in hand or still coming to rest: the list is not to be rebuilt.
    var busy: Bool { pull?.moving == true || landing != nil }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        finishLanding()
        guard carriable.contains(row), canCarry(row) else { return super.mouseDown(with: event) }
        // The row is picked when let go, not when pressed: carrying a space
        // does not open it.
        pull = Pull(row: row, start: point.y, to: row - carriable.lowerBound)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var now = pull else { return super.mouseDragged(with: event) }
        let travel = convert(event.locationInWindow, from: nil).y - now.start
        let from = now.row - carriable.lowerBound
        if !now.moving {
            guard carriable.count > 1, abs(travel) > TabCarry.slop else { return }
            now.views = carriable.compactMap { rowView(atRow: $0, makeIfNecessary: true) }
            guard now.views.count == carriable.count else { return }
            now.moving = true
            // What is carried goes over the rest, its glass just under it.
            if now.row == plateRow, let plate {
                Glide.stop(plate, "y")
                bound = nil
                addSubview(plate, positioned: .above, relativeTo: nil)
            }
            addSubview(now.views[from], positioned: .above, relativeTo: nil)
            for case let view as SidebarRow in now.views { view.calm() }
        }
        let first = rect(ofRow: carriable.lowerBound).minY
        let height = rect(ofRow: now.row).height
        let y = TabCarry.position(
            home: CGFloat(from) * height, travel: travel,
            total: height * CGFloat(carriable.count), length: height
        )
        // Under the hand there is no spring.
        let view = now.views[from]
        Glide.stop(view, "y")
        view.frame.origin.y = first + y
        if now.row == plateRow { plate?.frame.origin.y = view.frame.minY + SidebarPreference.gap / 2 }
        let others = [CGFloat](repeating: height, count: carriable.count - 1)
        let place = TabCarry.place(at: y, length: height, others: others, gap: 0)
        if place != now.to {
            now.to = place
            pull = now
            settle(now, from: from, held: true)
        }
        // The names under it melt away; under the open one they are read
        // through its glass.
        for (index, other) in now.views.enumerated() where index != from {
            let covered = max(0, height - abs(other.frame.minY - view.frame.minY)) / height
            other.alphaValue = now.row == plateRow ? 1 : 1 - covered
        }
        pull = now
        view.autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let now = pull else { return super.mouseUp(with: event) }
        guard now.moving else {
            pull = nil
            // As a button: let go off the row, nothing is picked.
            if rect(ofRow: now.row).contains(convert(event.locationInWindow, from: nil)) {
                selectRowIndexes([now.row], byExtendingSelection: false)
            }
            return
        }
        drop()
    }

    /// A second button while carrying sets the row down where it is.
    override func otherMouseDown(with event: NSEvent) {
        guard pull?.moving == true else { return super.otherMouseDown(with: event) }
        drop()
    }

    private func drop() {
        guard let now = pull else { return }
        pull = nil
        let from = now.row - carriable.lowerBound
        now.views.forEach { $0.alphaValue = 1 }
        landing = now.views
        settle(now, from: from, held: false)
        // Kept at once: the order is the header's too.
        if now.to != from { onCarried?(from, now.to) }
        landingCount += 1
        let this = landingCount
        DispatchQueue.main.asyncAfter(deadline: .now() + TabCarry.landing) { [weak self] in
            guard let self, this == landingCount else { return }
            finishLanding()
        }
    }

    private func finishLanding() {
        guard let views = landing else { return }
        landing = nil
        views.forEach { Glide.stop($0, "y") }
        if let plate {
            Glide.stop(plate, "y")
            bound = nil
            addSubview(plate, positioned: .below, relativeTo: nil)
        }
        onLanded?()
    }

    /// The rows take their places for the order as it would be.
    private func settle(_ now: Pull, from: Int, held: Bool) {
        let first = rect(ofRow: carriable.lowerBound).minY
        let height = rect(ofRow: now.row).height
        let spring = held ? TabCarry.making : TabCarry.resting
        for (slot, index) in TabCarry.order(now.views.count, from: from, to: now.to).enumerated() {
            if held, index == from { continue }
            let y = first + CGFloat(slot) * height
            slide(now.views[index], to: y, spring: spring)
            if carriable.lowerBound + index == plateRow, let plate {
                slide(plate, to: y + SidebarPreference.gap / 2, spring: spring)
            }
        }
    }

    private func slide(_ view: NSView, to y: CGFloat, spring: Spring) {
        Glide.value(view, "y", from: view.frame.minY, to: y, law: PointSpring(spring: spring)) {
            [weak view] in view?.frame.origin.y = $0
        }
    }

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
            // The press is the glass's to feel (owner 2026-12-24), and the
            // list's to act on.
            glass.onPress = { [weak self] in self?.pressPlate($0) }
            glass.onDrag = { [weak self] in self?.dragPlate($0) }
            glass.onRelease = { [weak self] in self?.releasePlate($0) }
            plate = glass
            return glass
        }()
        let from = glass.frame.minY
        let travel = animated && glass.superview === self && !glass.isHidden && from != target.minY
        if from != target.minY { press.light(false) }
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

    // MARK: The press on the chosen row

    /// The sidebar's own glass does not light the plate on it as the toolbar
    /// lights the open tab's, so the press is lit here (owner 2026-12-24).
    private let press = PressLight()

    private func pressPlate(_ event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        guard let plate else { return }
        // On a dark page over everything, adding light; on a light one right
        // over the glass and under the words, which white would wash out.
        if effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            addSubview(press, positioned: .above, relativeTo: nil)
        } else {
            addSubview(press, positioned: .above, relativeTo: plate)
        }
        press.frame = plate.frame
        press.light(true)
        // The chosen row is already chosen: only a space, to be carried, has
        // anything for the list to do. Its own tracking loop would also keep
        // the release from coming here.
        if carriable.contains(plateRow), canCarry(plateRow) { mouseDown(with: event) }
    }

    private func dragPlate(_ event: NSEvent) {
        if pull != nil { mouseDragged(with: event) }
        press.light(pull?.moving != true && plate?.frame.contains(convert(event.locationInWindow, from: nil)) == true)
    }

    private func releasePlate(_ event: NSEvent) {
        press.light(false)
        if pull != nil { mouseUp(with: event) }
    }

    /// On the chosen row the hit goes through to the glass under it, as a
    /// header tab's strip lets it; the «⋯» keeps its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        let here = convert(point, from: superview)
        guard hit != nil, !(hit is DotsButton), pull?.moving != true,
              let plate, !plate.isHidden, plate.frame.contains(here), row(at: here) == plateRow
        else { return hit }
        return plate.hitTest(here) ?? hit
    }

    override func layout() {
        super.layout()
        if let plate, plateRow >= 0 {
            plate.frame.size.width = bounds.width - 2 * SidebarPreference.plateInset
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if pull?.moving == true { return drop() }
        onRightClick?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

/// Light on the plate as long as it is held. Never darker than at rest
/// (owner 2026-12-24): on a light page the plate goes toward pure white.
private final class PressLight: NSView {
    private var on = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.cornerRadius = bounds.height / 2
        layer?.compositingFilter = dark ? "plusL" : nil
        layer?.backgroundColor = NSColor(white: 1, alpha: dark ? 0.06 : 0.8).cgColor
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func light(_ lit: Bool) {
        guard lit != on else { return }
        on = lit
        needsDisplay = true
        Glide.alpha(self, to: lit ? 1 : 0, law: Motion.faster.eased)
    }
}

/// A header tab laid flat: the sign in the плашка's seat, the name at 13 pt,
/// quiet until it is chosen or under the mouse.
private final class SidebarCell: NSTableCellView {
    /// «Архив», «Новый спейс», «Настройки»: a sign and a name.
    private let sign: NSView?
    private let title: NSTextField?
    /// A space's row is its header tab's face: the plate with its timer and
    /// number, the «⋯», the countdown to deletion (owner 2026-12-22).
    let face: TabFace?

    var lit = false { didSet { paint() } }
    var hovered = false { didSet { face?.isHovered = hovered } }
    /// The sign's middle from the row's left edge.
    private var middle: NSLayoutConstraint?
    private var signAt = SidebarPreference.signRest

    init(_ name: String, symbol: String) {
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = Palette.textPrimary
        image.imageScaling = .scaleNone
        let label = NSTextField(labelWithString: name)
        sign = image
        title = label
        face = nil
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13)
        label.textColor = Palette.textPrimary
        label.lineBreakMode = .byTruncatingTail
        for view in [image, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = label
        let middle = image.centerXAnchor.constraint(equalTo: leadingAnchor, constant: signAt)
        self.middle = middle
        NSLayoutConstraint.activate([
            middle,
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: SidebarPreference.signWidth),
            image.heightAnchor.constraint(equalToConstant: 17),
            // The label's own 2 pt make it the tab's 6 from the sign.
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -(SidebarPreference.plateInset + 8)),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
        ])
        paint()
    }

    init(face: TabFace) {
        sign = nil
        title = nil
        self.face = face
        super.init(frame: .zero)
        face.rowSign = signAt
        face.rowInset = SidebarPreference.plateInset
        addSubview(face)
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The signs stand under the red light's middle (owner 2026-12-22).
    override func layout() {
        signAt = SidebarPreference.signAt(in: self) ?? signAt
        if middle?.constant != signAt { middle?.constant = signAt }
        face?.rowSign = signAt
        face?.frame = bounds
        super.layout()
    }

    private func paint() {
        title?.alphaValue = lit ? 1 : 0.6
        sign?.alphaValue = lit ? 1 : 0.6
        face?.inked(lit)
    }
}

/// A section's name, as a system source list writes it; it starts where the
/// signs under it do.
private final class SidebarTitle: NSTableCellView {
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

/// The hover: the header tab's soft capsule.
private final class SidebarRow: NSTableRowView {
    private let hovers: Bool
    private let fill = HoverFill(alpha: 0.07)
    let ring = DropRing()
    private var hovered = false { didSet { paint() } }

    init(hovers: Bool) {
        self.hovers = hovers
        super.init(frame: .zero)
        addSubview(fill, positioned: .below, relativeTo: nil)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .enabledDuringMouseDrag, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        fill.frame = bounds.insetBy(dx: SidebarPreference.plateInset, dy: SidebarPreference.gap / 2)
        if ring.superview == nil { addSubview(ring, positioned: .above, relativeTo: nil) }
        ring.frame = fill.frame
    }

    override func mouseEntered(with event: NSEvent) { hovered = hovers }

    override func mouseExited(with event: NSEvent) { hovered = false }

    /// No hover, no dots: the row is in hand, or making way.
    func calm() { hovered = false }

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
        list.onSpaceMenu = { [weak self, weak list] id, anchor in
            self?.board.spaceTabs.openMenu(id, at: anchor) { color, icon in
                list?.preview(id, color: color, icon: icon)
            }
        }
        list.isDoomed = { [weak self] id in self?.board.spaceTabs.isDoomed(id) ?? false }
        list.onRevive = { [weak self] id in self?.board.spaceTabs.revive(id) }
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

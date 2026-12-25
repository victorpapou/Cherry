import Foundation
import AppKit
import YattFFIBindings
import CherryUI

/// The search-as-filter of v1 (yatt-core `board.rs Filter::matches`), on the
/// Swift snapshot rows: a case-insensitive substring on the title (v2 tasks
/// carry no notes field). Exposed for the unit tests.
enum TaskFilter {
    static func visible(
        _ rows: [TaskRow], text: String?, note: (TaskRow) -> Bool = { _ in false }
    ) -> [TaskRow] {
        guard let query = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !query.isEmpty
        else { return rows }
        // A match anywhere in a top-level task shows the whole of it.
        var result: [TaskRow] = []
        var block: [TaskRow] = []
        func close() {
            if block.contains(where: { matches($0, query) || note($0) }) { result += block }
            block = []
        }
        for row in rows {
            if row.parent == nil { close() }
            block.append(row)
        }
        close()
        return result
    }

    static func matches(_ row: TaskRow, _ text: String?) -> Bool {
        guard let needle = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !needle.isEmpty
        else { return false }
        return row.title.lowercased().contains(needle)
    }
}

/// Snapshot cache between the Rust `Core` and the AppKit board.
///
/// Swift never mutates task data itself: every structural change goes through
/// `dispatch`, and the board is redrawn only from `Core.snapshot(column)`.
/// The cache holds the last snapshot per column; views read it synchronously
/// (also right after `dispatch`, before the async listener callback arrives).
@MainActor
final class BoardStore {
    let core: Core
    static let filterChanged = Notification.Name("cherry.filterChanged")

    private var snapshots: [ColumnId: [TaskRow]] = [:]
    /// Called with the columns whose cached snapshot changed.
    var onChange: (([ColumnId]) -> Void)?
    /// Captures the columns Rust touched during `dispatch` (the listener
    /// fires synchronously on the dispatch thread).
    private let listener: CoreListenerBridge?

    init(core: Core, listener: CoreListenerBridge? = nil) {
        self.core = core
        self.listener = listener
        openSpace(UserDefaults.standard.string(forKey: Self.spaceKey))
    }

    // MARK: - Spaces

    private static let spaceKey = "space"
    private(set) var spaces: [SpaceInfo] = []
    private(set) var currentSpace = ""
    /// The accent in force (owner 2026-12-16): the open space's color while
    /// «Акцент цветом спейса» is on, the chosen one otherwise. Kept beside
    /// the spaces: everything reads the same value.
    private(set) var accentColor = Palette.accent

    /// The open space's color, `systemGray` when it has none (owner
    /// 2026-12-16): what the «Акцент цветом спейса» switch presses into.
    var currentSpaceColor: NSColor {
        spaces.first { $0.id == currentSpace }
            .flatMap { SpacePalette.color($0.color) } ?? .systemGray
    }
    /// Another space is open: the board draws its columns.
    var onSpaceChange: (() -> Void)?
    /// Posted on every space change: mirrors of the space state (the
    /// settings window) catch up (owner 2026-12-16).
    static let spaceChanged = Notification.Name("cherry.spaceChanged")

    private func spaceDidChange() {
        onSpaceChange?()
        NotificationCenter.default.post(name: Self.spaceChanged, object: nil)
    }
    /// Another space is about to open: the last moment the old one is whole.
    var onSpaceWillChange: (() -> Void)?

    /// Shows the columns of `id`, or of the first space if there is no such.
    private func openSpace(_ id: String?) {
        spaces = core.spaces()
        let space = spaces.first { $0.id == id } ?? spaces.first
        currentSpace = space?.id ?? ""
        refreshAccent()
        ColumnId.show(space?.columns ?? [])
        try? core.viewSpace(space: currentSpace)
        snapshots = [:]
        reload(columns: ColumnId.all)
    }

    func selectSpace(_ id: String) {
        guard id != currentSpace, spaces.contains(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(id, forKey: Self.spaceKey)
        onSpaceWillChange?()
        openSpace(id)
        spaceDidChange()
    }

    /// The column the running timer counts, by the rule of the core.
    var trackedColumn: ColumnId {
        let shown = core.runningSpace() ?? currentSpace
        return spaces.first { $0.id == shown }?.tracked ?? settings.workingColumn
    }

    /// The timer counts this column from now on.
    func trackColumn(_ id: ColumnId) {
        _ = try? dispatch([.setWorkingColumn(column: id)])
        spaces = core.spaces()
    }

    /// Where a task of `column` lands in another space.
    func destination(in space: String, from column: ColumnId) -> ColumnId? {
        let name = columns.first { $0.id == column }?.name
        let there = spaces.first { $0.id == space }?.columns ?? []
        return (there.first { $0.name == name } ?? there.first)?.id
    }

    /// Opens the space whose timer runs, so that a command acts on it.
    func showRunningSpace() {
        if let id = core.runningSpace() { selectSpace(id) }
    }

    /// Every change of data passes here (read-only until the update).
    private func gate() throws {
        guard UpdateLock.allowsEdit() else { throw UpdateRequired() }
    }

    func createSpace(name: String) throws {
        try gate()
        selectSpace(try adding { try core.createSpace(name: name) })
    }

    private func adding(_ create: () throws -> String) rethrows -> String {
        let id = try create()
        spaces = core.spaces()
        return id
    }

    func renameSpace(_ id: String, name: String) throws {
        try gate()
        try core.renameSpace(space: id, name: name)
        spaces = core.spaces()
        spaceDidChange()
    }

    func setSpaceColor(_ id: String, _ color: UInt8) throws {
        try gate()
        try core.setSpaceColor(space: id, color: color)
        spaces = core.spaces()
        refreshAccent()
        spaceDidChange()
    }

    /// Recomputes `accentColor` from the spaces and the toggle (owner
    /// 2026-12-16): one value per pass, nothing splashes mid-animation.
    func refreshAccent() {
        accentColor = SpaceAccent.isOn ? currentSpaceColor : AccentChoice.current.color
    }

    /// The tabs have already taken their places: nothing is drawn anew.
    func moveSpace(_ id: String, to index: Int) throws {
        try gate()
        try core.moveSpace(space: id, to: UInt32(max(0, index)))
        spaces = core.spaces()
    }

    func deleteSpace(_ id: String) throws {
        try gate()
        try core.deleteSpace(space: id)
        openSpace(currentSpace)
        spaceDidChange()
    }

    var columns: [ColumnInfo] {
        spaces.first { $0.id == currentSpace }?.columns ?? []
    }

    func addColumn(name: String) throws {
        try gate()
        _ = try core.addColumn(space: currentSpace, name: name, icon: "tray")
        columnsChanged()
    }

    /// A column for any space, the open one or not.
    func addColumn(name: String, icon: String, space: String) throws -> ColumnId {
        try gate()
        let id = try core.addColumn(space: space, name: name, icon: icon)
        columnsChanged()
        return id
    }

    func updateColumn(_ id: ColumnId, name: String, icon: String) throws {
        try gate()
        try core.updateColumn(column: id, name: name, icon: icon)
        columnsChanged()
    }

    func moveColumn(_ id: ColumnId, to index: Int) throws {
        try gate()
        try core.moveColumn(column: id, index: UInt32(max(index, 0)))
        columnsChanged()
    }

    func setDoneColumn(_ id: ColumnId) throws {
        try gate()
        try core.setDoneColumn(column: id)
        columnsChanged()
    }

    func deleteColumn(_ id: ColumnId, moveTo: ColumnId?) throws {
        try gate()
        try core.deleteColumn(column: id, moveTo: moveTo)
        columnsChanged()
    }

    private func columnsChanged() {
        openSpace(currentSpace)
        spaceDidChange()
    }

    func snapshot(_ column: ColumnId) -> [TaskRow] {
        snapshots[column] ?? []
    }

    /// The search text narrowing the board (v1 `Filter.text`): `nil` or blank
    /// shows everything. Set through `setFilter`, applied in `visibleSnapshot`.
    private(set) var filterText: String?

    /// Replaces the search text; the board re-reads `visibleSnapshot` when it
    /// changed (the full snapshots stay unfiltered — undo focus and the
    /// inspector keep seeing every task).
    func setFilter(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (trimmed?.isEmpty == false) ? trimmed : nil
        if next != filterText {
            // Open pages paint what the search found anew.
            defer { NotificationCenter.default.post(name: Self.filterChanged, object: nil) }
            filterText = next
            onChange?(ColumnId.all)
        }
    }

    /// The column's snapshot narrowed by the search text (v1 `Board::column`
    /// with `Filter::matches`): a top-level row matching the query keeps its
    /// whole subtree; other rows hide, their children ride with them.
    /// Whether the search text stands in the task's note.
    func noteMatches(_ row: TaskRow) -> Bool {
        guard row.hasNote, let needle = filterText, !needle.isEmpty else { return false }
        return core.page(id: row.taskId).contains {
            $0.kind == "paragraph" && $0.text.range(of: needle, options: .caseInsensitive) != nil
        }
    }

    func visibleSnapshot(_ column: ColumnId) -> [TaskRow] {
        TaskFilter.visible(snapshots[column] ?? [], text: filterText, note: noteMatches)
    }

    /// Re-read the given columns from Rust (the opening thread is the main
    /// thread; `Document` is not `Send`/`Sync`).
    func reload(columns: [ColumnId]) {
        var changed: [ColumnId] = []
        for column in columns {
            let rows = core.snapshot(column: column)
            if snapshots[column] != rows {
                snapshots[column] = rows
                changed.append(column)
            }
        }
        if !changed.isEmpty {
            onChange?(changed)
        } else {
            // The listener may still need to know a command was processed even
            // when the resulting snapshot is byte-identical.
            onChange?(columns)
        }
    }

    func reloadAll() {
        reload(columns: ColumnId.all)
    }

    /// The one setting so far, read from Rust on demand (main thread only).
    var autoMoveDone: Bool {
        core.settings().autoMoveDone
    }

    /// The full settings (phase 4c): the working column and the pomodoro
    /// durations ride along.
    var settings: Settings {
        core.settings()
    }

    /// Total time tracked on the task (phase 4c, the status menu rows).
    func taskTime(taskId: String) -> Int64 {
        core.taskTime(taskId: taskId).totalMs
    }

    /// One user action = one dispatch. A list with more than one command is
    /// wrapped in `Command.batch` so Rust opens a single history group.
    @discardableResult
    func dispatch(_ commands: [Command]) throws -> UInt64? {
        guard !commands.isEmpty else { return nil }
        // Read-only: stopping the timer is the one change still taken.
        if commands != [.timerStop] { try gate() }
        let command: Command
        if commands.count == 1 {
            command = commands[0]
        } else {
            command = .batch(commands: commands)
        }
        // Counted before the change: «completed» needs the state it leaves.
        let events = Telemetry.enabled && !Telemetry.practice ? Telemetry.events(for: command) { id in
            snapshots.values.joined().first { $0.taskId == id || $0.id == id }?.done ?? false
        } : []
        listener?.beginCapture()
        let id = try core.dispatch(cmd: command)
        // Refresh synchronously, but only the columns Rust reported as
        // touched: the other columns' documents did not change, so their
        // views must not re-apply (a full text rebuild costs ~30 ms at 500
        // rows). The listener may not have fired (e.g. an identical no-op):
        // fall back to re-reading everything.
        let touched = listener?.endCapture() ?? []
        reload(columns: touched.isEmpty ? ColumnId.all : touched)
        for (type, count) in events { Telemetry.send(type, count: count) }
        return id
    }
}

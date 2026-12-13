import AppKit
import YattFFIBindings
import YattUI

/// Whole tasks on the clipboard (owner 2026-12-13). Text goes out as titles,
/// indented; inside Yatt the tasks themselves are moved or copied. A cut one
/// stays, dimmed, until it is pasted: its note and pictures go with it.
@MainActor
enum BlockClipboard {
    private(set) static var taskIds: [String] = []
    private static var cutting = false
    private static var change = -1

    static var isCurrent: Bool { !taskIds.isEmpty && NSPasteboard.general.changeCount == change }
    static var cut: Set<String> { cutting && isCurrent ? Set(taskIds) : [] }

    static func take(_ roots: [TaskRow], text: String, cut: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        taskIds = roots.map(\.taskId)
        cutting = cut
        change = NSPasteboard.general.changeCount
    }

    static func clear() {
        taskIds = []
    }

    /// Puts them after the block of `row`, at its level.
    static func paste(after row: TaskRow?, in column: ColumnId, store: BoardStore) throws {
        try put(taskIds, moving: cutting, after: row, in: column, store: store)
        if cutting { clear() }
    }

    /// Moves or copies the tasks `taskIds` below the block of `row`.
    static func put(
        _ taskIds: [String], moving: Bool, after row: TaskRow?, in column: ColumnId, store: BoardStore
    ) throws {
        try store.dispatch(commands(taskIds, moving: moving, after: row, in: column, store: store))
    }

    static func commands(
        _ taskIds: [String], moving: Bool, after row: TaskRow?, in column: ColumnId, store: BoardStore
    ) -> [Command] {
        let rows = store.snapshot(column)
        var before: String?
        var parent: String?
        if let row, let at = rows.firstIndex(where: { $0.taskId == row.taskId }) {
            parent = rows[at].parent
            var next = at + 1
            while next < rows.count, rows[next].depth > rows[at].depth { next += 1 }
            if next < rows.count, rows[next].depth == rows[at].depth { before = rows[next].id }
        }
        let all = ColumnId.all.flatMap { store.snapshot($0) }
        return taskIds.compactMap { taskId -> Command? in
            guard let task = all.first(where: { $0.taskId == taskId }) else { return nil }
            return moving
                ? .place(id: task.id, to: column, parent: parent, before: before)
                : .duplicate(id: task.id, to: column, parent: parent, before: before)
        }
    }
}

import AppKit
import YattFFIBindings
import YattUI

/// Tasks picked one by one with ⌘-click, from any columns (owner
/// 2026-12-13). A range picked as text stays the editor's own selection.
@MainActor
enum BlockPick {
    static var ids: Set<String> = []
}

/// A selection that shows plates is a selection of tasks: the keys act on
/// them whole, subtasks along (owner 2026-12-13).
extension ColumnTextView {
    /// The first rows of the picked blocks: nothing under another picked one.
    /// The editors sharing one pick: the board's columns, or the page alone.
    private var group: [ColumnTextView] { BlockPick.ids.isEmpty ? [self] : peers?() ?? [self] }

    /// The picked blocks of every column, left to right.
    var allRoots: [TaskRow] { group.flatMap(\.pickedRoots) }

    var picksOneByOne: Bool { rows.contains { BlockPick.ids.contains($0.taskId) } }

    func redrawPick() {
        for editor in peers?() ?? [self] {
            editor.updateInsertionPointStateAndRestartTimer(true)
            editor.syncTreeStates()
            editor.needsDisplay = true
            editor.redrawDecorations()
        }
    }

    func clearPick() {
        guard !BlockPick.ids.isEmpty else { return }
        BlockPick.ids = []
        redrawPick()
    }

    /// ⌘-click: the task and what is under it join the pick, or leave it.
    func togglePick(_ index: Int) {
        guard rows.indices.contains(index), !(isPage && index == 0) else { return }
        flushPendingRename()
        // The board and the panel do not share a pick.
        BlockPick.ids.formIntersection((peers?() ?? [self]).flatMap { $0.rows.map(\.taskId) })
        // A range picked as text goes over into the pick.
        for editor in peers?() ?? [self] where editor.picksRows {
            for i in editor.rows.indices where editor.isPicked(i) {
                BlockPick.ids.insert(editor.rows[i].taskId)
            }
            editor.setSelectedRange(NSRange(location: editor.selectedRange().location, length: 0))
        }
        let ids = rows[index..<subtreeEnd(index)].map(\.taskId)
        if BlockPick.ids.contains(rows[index].taskId) {
            BlockPick.ids.subtract(ids)
        } else {
            BlockPick.ids.formUnion(ids)
        }
        window?.makeFirstResponder(self)
        if let range = titleRange(index) { setSelectedRange(NSRange(location: NSMaxRange(range), length: 0)) }
        redrawPick()
    }

    var pickedRoots: [TaskRow] {
        guard picksRows else { return [] }
        var roots: [TaskRow] = []
        var under: UInt32?
        for index in rows.indices {
            if let depth = under, rows[index].depth > depth { continue }
            under = nil
            if isPicked(index) {
                roots.append(rows[index])
                under = rows[index].depth
            }
        }
        return roots
    }

    func subtreeEnd(_ index: Int) -> Int {
        var end = index + 1
        while end < rows.count, rows[end].depth > rows[index].depth { end += 1 }
        return end
    }

    /// Selects rows `first...last` and everything under the last.
    private func pick(_ first: Int, _ last: Int) {
        clearPick()
        guard let start = titleRange(first), let end = titleRange(subtreeEnd(last) - 1) else { return }
        setSelectedRange(NSRange(location: start.location, length: NSMaxRange(end) - start.location))
        scrollRangeToVisible(selectedRange())
    }

    private var pickedSpan: (first: Int, last: Int)? {
        let picked = rows.indices.filter(isPicked)
        guard picksRows, let first = picked.first, let last = picked.last else { return nil }
        return (first, last)
    }

    /// Esc: from the caret to its task as a block, and back.
    func toggleBlockSelection() {
        if !BlockPick.ids.isEmpty { return clearPick() }
        if let span = pickedSpan, let range = titleRange(span.first) {
            setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
        } else if let index = caretRow {
            pick(index, index)
        }
    }

    /// Returns false if the key is not for blocks.
    func blockKey(_ event: NSEvent) -> Bool {
        guard let span = pickedSpan else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 51 || event.keyCode == 117 {
            deletePicked()
            return true
        }
        switch Int(event.keyCode) {
        case 125, 126:
            guard flags.subtracting(.shift).isEmpty else { return false }
            let down = event.keyCode == 125
            if flags.contains(.shift) {
                extend(down: down, span: span)
            } else {
                let next = down ? subtreeEnd(span.first) : span.first - 1
                if rows.indices.contains(next) { pick(next, next) }
            }
        case 36:
            guard flags.isEmpty else { return false }
            toggleBlockSelection()
        default:
            return false
        }
        return true
    }

    /// ⇧↑↓ moves the far end from where the picking began, both ways.
    private func extend(down: Bool, span: (first: Int, last: Int)) {
        var (anchor, head) = blockEnds ?? (0, 0)
        if blockEnds == nil || picked(anchor, head) != selectedRange() {
            (anchor, head) = down ? (span.first, span.last) : (span.last, span.first)
        }
        let next: Int
        if down {
            next = head >= anchor ? subtreeEnd(head) : min(subtreeEnd(head), anchor)
        } else {
            next = head - 1
        }
        guard rows.indices.contains(next) else { return }
        blockEnds = (anchor, next)
        pick(min(anchor, next), max(anchor, next))
    }

    private func picked(_ one: Int, _ other: Int) -> NSRange? {
        guard rows.indices.contains(one), rows.indices.contains(other),
              let start = titleRange(min(one, other)),
              let end = titleRange(subtreeEnd(max(one, other)) - 1)
        else { return nil }
        return NSRange(location: start.location, length: NSMaxRange(end) - start.location)
    }

    /// Runs a change and picks the same tasks again.
    func keepingPicked(_ change: () -> Void) {
        // The one-by-one pick is by task and stays through a change.
        guard BlockPick.ids.isEmpty, picksRows, let span = pickedSpan else { return change() }
        let (first, last) = (rows[span.first].taskId, rows[span.last].taskId)
        change()
        apply(rows: fetchRows())
        guard let start = rows.firstIndex(where: { $0.taskId == first }),
              let end = rows.firstIndex(where: { $0.taskId == last }),
              let from = titleRange(start), let to = titleRange(end), NSMaxRange(to) >= from.location
        else { return }
        setSelectedRange(NSRange(location: from.location, length: NSMaxRange(to) - from.location))
    }

    /// ⌘ with an arrow takes every picked block along.
    func movePicked(_ key: Int) {
        flushPendingRename()
        let all = allRoots
        let roots = pickedRoots
        var commands: [Command] = []
        if key == 123 || key == 124 {
            let index = column.index + (key == 123 ? -1 : 1)
            guard !isPage, ColumnId.all.indices.contains(index), !all.isEmpty else { return }
            commands = [.move(ids: all.map(\.id), to: ColumnId.all[index], after: nil)]
        } else {
            guard let first = roots.first, let last = roots.last else { return }
            // Among siblings of one column only, past the neighbour.
            guard roots.count == all.count, roots.allSatisfy({ $0.parent == first.parent }),
                  let start = rows.firstIndex(where: { $0.id == first.id }),
                  let end = rows.firstIndex(where: { $0.id == last.id })
            else { return NSSound.beep() }
            let before: String?
            if key == 126 {
                guard let previous = rows[..<start].last(where: { $0.depth <= first.depth }),
                      previous.depth == first.depth, !(isPage && previous.id == rows.first?.id)
                else { return }
                before = previous.id
            } else {
                let next = subtreeEnd(end)
                guard next < rows.count, rows[next].depth == last.depth else { return }
                let after = subtreeEnd(next)
                before = after < rows.count && rows[after].depth == last.depth ? rows[after].id : nil
            }
            // A page's own rows name no parent for its first level.
            let parent = isPage ? first.parent ?? rows.first?.id : first.parent
            commands = roots.map { .place(id: $0.id, to: column, parent: parent, before: before) }
        }
        keepingPicked {
            do {
                try store.dispatch(commands)
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
            apply(rows: fetchRows())
        }
        redrawPick()
    }

    @objc func menuDuplicate(_ sender: Any?) { duplicatePicked() }

    @objc func menuSendToNotion(_ sender: Any?) {
        flushPendingRename()
        let roots = picksRows ? allRoots : caretRow.map { [rows[$0]] } ?? []
        NotionSend.append(NotionSend.tasks(roots.map(\.id), in: group))
    }

    /// ⌘D: copies of the picked tasks, or of the one with the caret, right
    /// below them, each in its own column.
    func duplicatePicked() {
        flushPendingRename()
        var commands: [Command] = []
        for editor in group {
            let roots = editor.picksRows
                ? editor.pickedRoots
                : BlockPick.ids.isEmpty ? editor.caretRow.map { [editor.rows[$0]] } ?? [] : []
            guard let last = roots.last, !(editor.isPage && last.id == editor.rows.first?.id) else { continue }
            commands += BlockClipboard.commands(
                roots.map(\.taskId), moving: false, after: last, in: editor.column, store: store
            )
        }
        guard !commands.isEmpty else { return }
        do {
            try store.dispatch(commands)
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
        clearPick()
    }

    func copyPicked(cut: Bool) {
        var lines: [String] = []
        for editor in group {
            for root in editor.pickedRoots {
                guard let start = editor.rows.firstIndex(where: { $0.id == root.id }) else { continue }
                for row in editor.rows[start..<editor.subtreeEnd(start)] {
                    lines.append(DragOut.line(row, under: root))
                }
            }
        }
        BlockClipboard.take(allRoots, text: lines.joined(separator: "\n"), cut: cut)
        needsDisplay = true
        superview?.window?.contentView?.needsDisplay = true
    }
}

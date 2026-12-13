import AppKit
import YattFFIBindings
import YattUI

/// A selection that shows plates is a selection of tasks: the keys act on
/// them whole, subtasks along (owner 2026-12-13).
extension ColumnTextView {
    /// The first rows of the picked blocks: nothing under another picked one.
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
        guard picksRows, let span = pickedSpan else { return change() }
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
        let roots = pickedRoots
        guard let first = roots.first, let last = roots.last else { return }
        var commands: [Command] = []
        if key == 123 || key == 124 {
            let index = column.index + (key == 123 ? -1 : 1)
            guard ColumnId.all.indices.contains(index) else { return }
            commands = [.move(ids: roots.map(\.id), to: ColumnId.all[index], after: nil)]
        } else {
            // Among siblings only, past the neighbour.
            guard roots.allSatisfy({ $0.parent == first.parent }),
                  let start = rows.firstIndex(where: { $0.id == first.id }),
                  let end = rows.firstIndex(where: { $0.id == last.id })
            else { return NSSound.beep() }
            let before: String?
            if key == 126 {
                guard let previous = rows[..<start].last(where: { $0.depth <= first.depth }),
                      previous.depth == first.depth
                else { return }
                before = previous.id
            } else {
                let next = subtreeEnd(end)
                guard next < rows.count, rows[next].depth == last.depth else { return }
                let after = subtreeEnd(next)
                before = after < rows.count && rows[after].depth == last.depth ? rows[after].id : nil
            }
            commands = roots.map { .place(id: $0.id, to: column, parent: $0.parent, before: before) }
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
    }

    /// ⌘D: copies of the picked tasks, or of the one with the caret, right
    /// below them.
    func duplicatePicked() {
        flushPendingRename()
        let roots = picksRows ? pickedRoots : caretRow.map { [rows[$0]] } ?? []
        guard let last = roots.last else { return }
        do {
            try BlockClipboard.put(roots.map(\.taskId), moving: false, after: last, in: column, store: store)
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    func copyPicked(cut: Bool) {
        let roots = pickedRoots
        var lines: [String] = []
        for root in roots {
            guard let start = rows.firstIndex(where: { $0.id == root.id }) else { continue }
            for row in rows[start..<subtreeEnd(start)] {
                lines.append(String(repeating: "  ", count: Int(row.depth - root.depth)) + row.title)
            }
        }
        BlockClipboard.take(roots, text: lines.joined(separator: "\n"), cut: cut)
        needsDisplay = true
        superview?.window?.contentView?.needsDisplay = true
    }
}

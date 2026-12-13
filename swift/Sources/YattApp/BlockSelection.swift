import AppKit
import YattFFIBindings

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
        switch Int(event.keyCode) {
        case 125, 126:
            guard flags.subtracting(.shift).isEmpty else { return false }
            let down = event.keyCode == 125
            if flags.contains(.shift) {
                if down {
                    let next = subtreeEnd(span.last)
                    if next < rows.count { pick(span.first, next) }
                } else if span.first > 0 {
                    pick(span.first - 1, span.last)
                }
            } else {
                let next = down ? subtreeEnd(span.first) : span.first - 1
                if rows.indices.contains(next) { pick(next, next) }
            }
        case 36:
            guard flags.isEmpty else { return false }
            toggleBlockSelection()
        case 51, 117:
            guard flags.isEmpty else { return false }
            deletePicked()
        default:
            return false
        }
        return true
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

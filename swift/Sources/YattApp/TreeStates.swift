import AppKit
import SwiftUI

/// A branch gives way to a plate (owner 2026-12-13): it starts a gap below
/// the parent's, its turn into a lit child is not drawn, moving with the plate's fade, and after
/// a move it is drawn anew along its path.
extension ColumnTextView {
    private var litTasks: Set<String> {
        var lit: Set<String> = []
        if let hover = commandHover, rows.indices.contains(hover.row) { lit.insert(rows[hover.row].taskId) }
        // The task open in the sidebar stands on a plate too.
        if let open = Self.openTaskId, rows.contains(where: { $0.taskId == open }) { lit.insert(open) }
        if picksRows { lit.formUnion(rows.indices.filter(isPicked).map { rows[$0].taskId }) }
        return lit
    }

    func syncTreeStates() {
        guard !isPage else { return }
        let lit = litTasks
        guard lit != litBranches else { return }
        let changed = lit.symmetricDifference(litBranches)
        litBranches = lit
        for id in changed {
            Glide.value(self, "tree-\(id)", from: hiddenBranches[id] ?? 0, to: lit.contains(id) ? 1 : 0,
                        law: Motion.normal.eased) { [weak self] value in
                self?.hiddenBranches[id] = min(max(value, 0), 1)
                self?.redrawDecorations()
            }
        }
    }

    /// The branches of tasks that have just landed run out from their parents.
    func connect(_ taskIds: Set<String>) {
        guard !isPage, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Only what got a new parent: branches inside a carried task came
        // with it and stay drawn.
        var above: [String] = []
        var roots: [String] = []
        for row in rows {
            above.removeLast(max(above.count - Int(row.depth), 0))
            if taskIds.contains(row.taskId), !above.contains(where: taskIds.contains) { roots.append(row.taskId) }
            above.append(row.taskId)
        }
        for id in roots {
            drawnBranches[id] = 0
            Glide.value(self, "draw-\(id)", from: 0, to: 1, law: Motion.normal.eased, apply: { [weak self] value in
                self?.drawnBranches[id] = min(max(value, 0), 1)
                self?.redrawDecorations()
            }, done: { [weak self] in
                self?.drawnBranches[id] = nil
                self?.redrawDecorations()
            })
        }
        redrawDecorations()
    }

    /// The branch into row `index` under its plates: `start` moved below the
    /// parent's, how much of it shows inside its own, how far it has run.
    func branch(into index: Int, start: CGFloat) -> (start: CGFloat, inside: CGFloat, length: CGFloat) {
        guard rows.indices.contains(index) else { return (start, 1, 1) }
        var parent = index - 1
        while parent >= 0, rows[parent].depth >= rows[index].depth { parent -= 1 }
        var top = start
        if parent >= 0, let hidden = hiddenBranches[rows[parent].taskId], let plate = rowArea(parent) {
            top += max(plate.maxY + 6 - start, 0) * hidden
        }
        return (top, 1 - (hiddenBranches[rows[index].taskId] ?? 0), drawnBranches[rows[index].taskId] ?? 1)
    }
}

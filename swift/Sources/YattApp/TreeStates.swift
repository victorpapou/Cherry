import AppKit
import SwiftUI

/// A branch is drawn only between tasks at rest (owner 2026-12-13): it fades
/// with the plate that comes over either end, and after a move it is drawn
/// anew along its path.
extension ColumnTextView {
    private var litTasks: Set<String> {
        var lit: Set<String> = []
        if let hover = commandHover, rows.indices.contains(hover.row) { lit.insert(rows[hover.row].taskId) }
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
        for id in taskIds where rows.contains(where: { $0.taskId == id }) {
            drawnBranches[id] = 0
            Glide.value(self, "draw-\(id)", from: 0, to: 1, law: Motion.slow.eased, apply: { [weak self] value in
                self?.drawnBranches[id] = min(max(value, 0), 1)
                self?.redrawDecorations()
            }, done: { [weak self] in
                self?.drawnBranches[id] = nil
                self?.redrawDecorations()
            })
        }
        redrawDecorations()
    }

    /// How much of the branch into row `index` shows: its alpha and its length.
    func branch(into index: Int) -> (alpha: CGFloat, length: CGFloat) {
        guard rows.indices.contains(index) else { return (1, 1) }
        var parent = index - 1
        while parent >= 0, rows[parent].depth >= rows[index].depth { parent -= 1 }
        let ends = [rows[index].taskId, parent >= 0 ? rows[parent].taskId : ""]
        let hidden = ends.map { hiddenBranches[$0] ?? 0 }.max() ?? 0
        let drawn = ends.map { drawnBranches[$0] ?? 1 }.min() ?? 1
        return (1 - hidden, drawn)
    }
}

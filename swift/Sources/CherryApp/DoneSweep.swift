import AppKit
import YattFFIBindings
import CherryUI

/// How many are ticked, as a chip on the column's icon, which is cut out
/// around it (owner 2026-12-13). The icon under it takes the click.
final class DoneBadge: NSView {
    var count = 0 {
        didSet { if count != oldValue { needsDisplay = true } }
    }
    var hovered = false { didSet { needsDisplay = true } }
    private static let height: CGFloat = 13

    private var label: NSAttributedString {
        NSAttributedString(string: "\(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: Palette.accent,
        ])
    }

    var size: NSSize { NSSize(width: max(Self.height, ceil(label.size().width) + 7), height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        // The soft tint, mixed with the board so nothing shows through it.
        (Palette.contentBG.blended(withFraction: hovered ? 0.3 : 0.18, of: Palette.accent) ?? Palette.accent).setFill()
        TaskImages.continuous(bounds, bounds.height / 2).fill()
        let text = label
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a click on the icon takes: ticked tasks with nothing unticked under them,
/// each with its subtasks. A ticked subtask of an open task stays.
enum DoneSweep {
    static func pick(_ rows: [TaskRow]) -> (roots: [String], all: Set<String>) {
        var roots: [String] = []
        var all: Set<String> = []
        var index = 0
        while index < rows.count {
            var end = index + 1
            while end < rows.count, rows[end].depth > 0 { end += 1 }
            if rows[index..<end].allSatisfy(\.done) {
                roots.append(rows[index].id)
                all.formUnion(rows[index..<end].map(\.taskId))
            }
            index = end
        }
        return (roots, all)
    }
}

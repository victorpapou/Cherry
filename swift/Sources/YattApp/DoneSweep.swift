import AppKit
import YattFFIBindings
import YattUI

/// «✓ 3 →» beside a column's name: sends what is ticked to «Готово»
/// (owner 2026-12-13: a soft accent capsule, no glass).
final class DoneSweepButton: NSView {
    var onClick: (() -> Void)?
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            setAccessibilityLabel("Убрать готовые в «Готово»: \(count)")
            needsDisplay = true
        }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private static let height: CGFloat = 20
    private static let pad: CGFloat = 8

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "Убрать готовые в «Готово»"
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var label: NSAttributedString {
        NSAttributedString(string: "✓ \(count) →", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.controlAccentColor,
        ])
    }

    var size: NSSize { NSSize(width: ceil(label.size().width) + 2 * Self.pad, height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(hovered ? 0.22 : 0.12).setFill()
        TaskImages.continuous(bounds, bounds.height / 2).fill()
        let text = label
        text.draw(at: NSPoint(x: Self.pad, y: (bounds.height - text.size().height) / 2))
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// What the button takes: ticked tasks with nothing unticked under them,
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

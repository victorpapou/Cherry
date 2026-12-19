import AppKit

/// What a hand-drawn button shares: it knows when the pointer is over it and
/// when it is held down, and runs `onClick` when let go inside.
class HoverView: NSView {
    var onClick: (() -> Void)?

    var hovered = false {
        didSet { hoverChanged() }
    }
    var pressed = false {
        didSet { pressChanged() }
    }

    private var hoverArea: NSTrackingArea?
    var trackingOptions: NSTrackingArea.Options {
        [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        watchPointer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func hoverChanged() {}
    func pressChanged() {}
    func clicked(_ event: NSEvent) { onClick?() }

    private func watchPointer() {
        hoverArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: trackingOptions, owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        watchPointer()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { clicked(event) }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

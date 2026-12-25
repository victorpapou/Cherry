import AppKit
import CherryUI

/// An `NSButton` with a hand-drawn hover: the streaming press of
/// `PressHoldButton`, plus the rule that leaving the tile mid-press does not
/// switch the hover off. The release re-checks where the pointer really is.
class HoverHoldButton: PressHoldButton {
    var hovered = false {
        didSet { hoverChanged() }
    }

    private var hoverArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        onEndPress = { [weak self] event in
            guard let self else { return }
            hovered = bounds.contains(convert(event.locationInWindow, from: nil))
        }
        watchPointer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        onEndPress = { [weak self] event in
            guard let self else { return }
            hovered = bounds.contains(convert(event.locationInWindow, from: nil))
        }
        watchPointer()
    }

    func hoverChanged() {}

    private func watchPointer() {
        hoverArea.map(removeTrackingArea)
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        watchPointer()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) {
        guard !isHighlighted else { return }
        hovered = false
    }
}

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
    override func mouseExited(with event: NSEvent) {
        // A press carried outside keeps its hover until the release, as the
        // glass buttons' ink does (owner 2026-12-21).
        guard !pressed else { return }
        hovered = false
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseDragged(with event: NSEvent) {
        // `pressed` is the hold itself, not a point-in-bounds state: pulling
        // sideways must not drop the hover while the mouse is still down.
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        hovered = inside
        if inside { clicked(event) }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

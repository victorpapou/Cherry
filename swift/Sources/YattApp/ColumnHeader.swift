import AppKit
import YattUI

/// A clickable part of a column's header, drawn by what lies under it. Right
/// clicks go on to the header's menu.
final class HeaderControl: NSView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    /// A soft fill under the mouse, for a part that shows no other sign.
    var fills = false
    var round: CGFloat = 6

    private var hovered = false {
        didSet {
            if fills {
                let fade = CATransition()
                fade.duration = Motion.Time.fast
                wantsLayer = true
                layer?.add(fade, forKey: "hover")
                needsDisplay = true
            }
            onHover?(hovered)
        }
    }

    /// The token of the host window's resign watch.
    private var keyWatch: NSObjectProtocol?

    init(_ label: String) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    /// The pointer's exit is not promised: a popover over us takes the key
    /// (the glass menus do) and the events with it, so the exit from a part
    /// under the mouse never arrives and its hover hangs. Its opening ends
    /// the hover for good; if the pointer is still here when it shuts, the
    /// view hears `mouseEntered` again.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyWatch { NotificationCenter.default.removeObserver(keyWatch) }
        keyWatch = nil
        guard let window else { return }
        keyWatch = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.endHover() } }
    }

    /// The hover is off without the pointer's say-so.
    private func endHover() {
        guard hovered else { return }
        hovered = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard fills, hovered else { return }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath.smooth(bounds, radius: round).fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {
        guard let onRightClick else { return super.rightMouseDown(with: event) }
        onRightClick()
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount == 2, let onDoubleClick { return onDoubleClick() }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// The column's icons to choose from, six in a row.
final class IconGrid: NSView {
    private static let cell: CGFloat = 30
    private static let inset: CGFloat = 8
    private static let perRow = 6
    private let pick: (String) -> Void
    private let names: [String]
    private let current: String
    private var icons: [NSImageView] = []
    /// What the chosen sign is painted with.
    var tint = Palette.accent {
        didSet {
            for (name, icon) in zip(names, icons) where name == current { icon.contentTintColor = tint }
        }
    }

    init(
        _ names: [String], current: String, preview: @escaping (String?) -> Void,
        pick: @escaping (String) -> Void
    ) {
        self.names = names
        self.current = current
        self.pick = pick
        let rows = (names.count + Self.perRow - 1) / Self.perRow
        super.init(frame: NSRect(
            x: 0, y: 0,
            width: CGFloat(Self.perRow) * Self.cell + 2 * Self.inset,
            height: CGFloat(rows) * Self.cell + 2 * Self.inset
        ))
        for (index, name) in names.enumerated() {
            let control = HeaderControl(name)
            control.fills = true
            // Concentric with the menu's corner it sits in.
            control.round = GlassMenu.radius - Self.inset
            control.frame = NSRect(
                x: Self.inset + CGFloat(index % Self.perRow) * Self.cell,
                y: Self.inset + CGFloat(index / Self.perRow) * Self.cell,
                width: Self.cell, height: Self.cell
            )
            control.onClick = { [weak self] in self?.pick(name) }
            control.onHover = { preview($0 ? name : nil) }
            let icon = NSImageView(frame: control.bounds)
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .heavy))
            icon.contentTintColor = name == current ? Palette.accent : Palette.textPrimary
            control.addSubview(icon)
            icons.append(icon)
            addSubview(control)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
}

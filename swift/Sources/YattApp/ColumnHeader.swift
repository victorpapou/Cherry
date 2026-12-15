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
    var fills = false {
        didSet {
            // The plate's right to stand is decided from outside (the
            // column's tick count). The change must lay the fill out even
            // when the pointer sits still, or the painted plate hangs over
            // a click that emptied the column and nobody draws over it
            // again.
            guard fills != oldValue else { return }
            needsLayout = true
            if !fills { fill.show(false, fading: false) }
        }
    }
    var round: CGFloat = 6

    /// The soft fill under the mouse, in a view of its own: its fade must
    /// never touch what sits above it — a transition on the whole control
    /// crossfaded the cell and the bounce inside it snapped (owner
    /// 2026-12-15).
    private let fill = HoverFill(alpha: 0.08)

    private var hovered = false {
        didSet {
            if fills { fill.show(hovered) }
            onHover?(hovered)
        }
    }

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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard fills else { return }
        if fill.superview == nil { addSubview(fill, positioned: .below, relativeTo: nil) }
        fill.radius = round
        fill.frame = bounds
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
    /// A light wash of the chosen colour behind the chosen icon.
    private let wash = WashView()
    /// What the chosen sign is painted with.
    var tint = Palette.accent {
        didSet {
            guard tint != oldValue else { return }
            // The colour flows at the plate's speed (owner 2026-12-15).
            if window != nil {
                let fade = CATransition()
                fade.duration = Motion.Time.fast
                wash.wantsLayer = true
                wash.layer?.add(fade, forKey: "tint")
            }
            wash.tint = tint
            if let index = names.firstIndex(of: current), icons.indices.contains(index) {
                let icon = icons[index]
                if window != nil {
                    let fade = CATransition()
                    fade.duration = Motion.Time.fast
                    icon.wantsLayer = true
                    icon.layer?.add(fade, forKey: "tint")
                }
                icon.contentTintColor = tint
            }
        }
    }

    /// The bounce plays out: a hover that returns mid-flight waits for the
    /// last one to finish (owner 2026-12-15).
    private var bounced: [String: Date] = [:]
    /// The system bounce runs about half a second.
    private static let bounceGap: TimeInterval = 0.5

    /// A light wash of a colour, rounded like the cells.
    private final class WashView: NSView {
        var tint: NSColor = .clear { didSet { needsDisplay = true } }
        var round: CGFloat = 6

        override func draw(_ dirtyRect: NSRect) {
            // DESIGN-TODO: the wash's strength — no value in the layout.
            tint.withAlphaComponent(0.12).setFill()
            NSBezierPath.smooth(bounds, radius: round).fill()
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
        wash.round = GlassMenu.radius - Self.inset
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
            let icon = NSImageView(frame: control.bounds)
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .heavy))
            // The chosen one stands on its wash in the chosen colour; the
            // rest go by opacity, as the idle tabs do (owner 2026-12-15).
            icon.alphaValue = name == current ? 1 : 0.8
            icon.contentTintColor = name == current ? tint : Palette.textPrimary
            control.onHover = { [weak self] inside in
                preview(inside ? name : nil)
                // The sign bounces under the mouse, and a bounce is let
                // finish: a hover that returns mid-flight waits (owner
                // 2026-12-15).
                guard let self, inside else { return }
                let last = self.bounced[name] ?? .distantPast
                guard Date().timeIntervalSince(last) >= Self.bounceGap else { return }
                self.bounced[name] = Date()
                icon.addSymbolEffect(.bounce.byLayer)
            }
            if name == current {
                wash.frame = control.frame
                wash.tint = tint
            }
            control.addSubview(icon)
            icons.append(icon)
            addSubview(control)
        }
        addSubview(wash, positioned: .below, relativeTo: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
}

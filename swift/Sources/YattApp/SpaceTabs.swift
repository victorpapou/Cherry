import AppKit
import YattFFIBindings
import YattUI

/// The spaces along the header, as tabs (owner 2026-12-12: «как в ноушене»).
/// A capsule of Liquid Glass slides under the open one; the names stay put. Right click renames or deletes.
final class SpaceTabs: NSView {
    var onSelect: ((String) -> Void)?
    var onAdd: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onDelete: ((String) -> Void)?

    private let plate = TabPlate()
    /// The names beside the glass; the ones under it are drawn by the glass.
    private let names = NamesView()
    private var tabs: [(id: String, button: NSButton)] = []
    private var current = ""
    private let addButton: NSButton = TabButton()

    private static let height: CGFloat = 24
    private static let padding: CGFloat = 10
    private static let gap: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(plate)
        names.wantsLayer = true
        addSubview(names)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Новый спейс")
        addButton.isBordered = false
        addButton.contentTintColor = Palette.textSecondary
        addButton.toolTip = "Новый спейс"
        addButton.target = self
        addButton.action = #selector(add)
        addSubview(addButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let width = tabs.reduce(0) { $0 + tabWidth($1.button) + Self.gap }
        return NSSize(width: width + Self.height, height: Self.height)
    }

    func show(_ spaces: [SpaceInfo], current: String) {
        let moved = current != self.current && !self.current.isEmpty
        self.current = current
        tabs.forEach { $0.button.removeFromSuperview() }
        tabs = spaces.enumerated().map { index, space in
            let button = TabButton(title: space.name, target: self, action: #selector(select(_:)))
            button.isBordered = false
            button.tag = index
            button.attributedTitle = title(space.name, space.id == current ? Palette.textPrimary : Palette.textSecondary)
            button.isCurrent = space.id == current
            if index < 9 { button.toolTip = "⌘\(index + 1)" }
            let menu = NSMenu()
            menu.addItem(item("Переименовать…", #selector(rename(_:)), space.id))
            if spaces.count > 1 {
                menu.addItem(item("Удалить…", #selector(remove(_:)), space.id))
            }
            button.menu = menu
            if space.id == current {
                plate.menu = menu
            }
            names.addSubview(button)
            return (space.id, button)
        }
        var x: CGFloat = 0
        plate.show(spaces.enumerated().map { index, space in
            let width = tabWidth(tabs[index].button)
            defer { x += width + Self.gap }
            return (title(space.name, Palette.textPrimary), NSRect(x: x, y: 0, width: width, height: Self.height))
        })
        invalidateIntrinsicContentSize()
        needsLayout = true
        place(animated: moved)
    }

    /// Another space's tab under the point, with its frame in the window.
    func tab(at point: NSPoint) -> (id: String, frame: NSRect)? {
        let local = convert(point, from: nil)
        guard let tab = tabs.first(where: { $0.id != current && $0.button.frame.contains(local) })
        else { return nil }
        return (tab.id, convert(tab.button.frame, to: nil))
    }

    /// Marks the tab a dragged task would be dropped on.
    func highlight(_ id: String?) {
        for tab in tabs {
            tab.button.wantsLayer = true
            tab.button.layer?.cornerRadius = 8
            tab.button.layer?.borderWidth = tab.id == id ? 2 : 0
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tab.button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            }
        }
    }

    override func layout() {
        super.layout()
        names.frame = bounds
        var x: CGFloat = 0
        for tab in tabs {
            let width = tabWidth(tab.button)
            tab.button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
            x += width + Self.gap
        }
        addButton.frame = NSRect(x: x, y: 0, width: Self.height, height: Self.height)
        place(animated: false)
    }

    private func title(_ text: String, _ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: color,
            .paragraphStyle: style,
        ])
    }

    private func tabWidth(_ button: NSButton) -> CGFloat {
        ceil(button.attributedTitle.size().width) + 2 * Self.padding
    }

    private func place(animated: Bool) {
        var x: CGFloat = 0
        for tab in tabs {
            let width = tabWidth(tab.button)
            tab.button.alphaValue = tab.id == current ? 0 : 1
            if tab.id == current {
                let frame = NSRect(x: x, y: 0, width: width, height: Self.height)
                if animated, window != nil {
                    Glide.span(plate, x: frame.minX, width: frame.width, spring: Tuning.slight)
                } else if !Glide.isMoving(plate) {
                    plate.frame = frame
                }
            }
            x += width + Self.gap
        }
    }

    private func item(_ title: String, _ action: Selector, _ id: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return item
    }

    @objc private func select(_ sender: NSButton) {
        guard tabs.indices.contains(sender.tag) else { return }
        onSelect?(tabs[sender.tag].id)
    }

    @objc private func add() { onAdd?() }

    @objc private func rename(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map { onRename?($0) }
    }

    @objc private func remove(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map { onDelete?($0) }
    }
}

/// Never drags the window; a right click opens its menu (the toolbar would
/// otherwise take it). The open tab lets the mouse through to the glass.
private final class TabButton: NSButton {
    var isCurrent = false {
        didSet { if isCurrent { hover.alphaValue = 0 } }
    }
    /// The soft fill under the mouse.
    private let hover = HoverFill()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    override func layout() {
        super.layout()
        if hover.superview == nil {
            hover.alphaValue = 0
            addSubview(hover, positioned: .below, relativeTo: nil)
        }
        hover.frame = bounds
    }

    override func mouseEntered(with event: NSEvent) {
        if !isCurrent { Glide.alpha(hover, to: 1, law: Tuning.drag) }
    }

    override func mouseExited(with event: NSEvent) {
        Glide.alpha(hover, to: 0)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isCurrent ? nil : super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

/// Holds the names; clicks on nothing fall through to the glass.
private final class NamesView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

private final class HoverFill: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternarySystemFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The same interactive glass the header buttons are made of.
private final class TabPlate: NSView {
    private let surface: NSView
    private let content = NSView()

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            glass.contentView = content
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.state = .active
            effect.wantsLayer = true
            effect.addSubview(content)
            surface = effect
        }
        super.init(frame: frame)
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Every tab's name, where it stands among the tabs. They are placed
    /// against the capsule's own movement, so they stay still as it slides.
    private var names: [(label: NSTextField, at: NSRect)] = []

    func show(_ titles: [(NSAttributedString, NSRect)]) {
        names.forEach { $0.label.removeFromSuperview() }
        names = titles.map { title, rect in
            let label = NSTextField(labelWithString: "")
            label.attributedStringValue = title
            content.addSubview(label)
            return (label, rect)
        }
        pin()
    }

    private func pin() {
        for name in names {
            let height = name.label.fittingSize.height
            name.label.frame = NSRect(
                x: name.at.minX - frame.minX, y: (bounds.height - height) / 2,
                width: name.at.width, height: height
            )
        }
    }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        pin()
    }

    override func layout() {
        super.layout()
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        pin()
        surface.frame = bounds
        content.frame = bounds
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = bounds.height / 2
        } else {
            surface.layer?.cornerRadius = bounds.height / 2
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

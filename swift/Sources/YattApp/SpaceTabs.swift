import AppKit
import YattFFIBindings
import YattUI

/// The spaces beside the traffic lights, as tabs. A capsule of Liquid Glass
/// slides under the open one; a tab under the mouse shows «⋯», its name
/// melting away beneath (owner 2026-12-12, the reference: Radian).
final class SpaceTabs: NSView {
    var onSelect: ((String) -> Void)?
    var onAdd: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onDelete: ((String) -> Void)?

    private let plate = TabPlate()
    /// The names beside the glass; the ones under it are drawn by the glass,
    /// which would blur anything laid over it.
    private let strip = StripView()
    private var tabs: [(id: String, button: TabButton, face: TabFace, menu: NSMenu)] = []
    private var current = ""
    private var hovered: Int?
    private let addButton = NSButton()

    private static let height: CGFloat = 24
    private static let padding: CGFloat = 14
    private static let gap: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(plate)
        strip.wantsLayer = true
        addSubview(strip)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Новый спейс")
        addButton.isBordered = false
        addButton.contentTintColor = Palette.textSecondary
        addButton.toolTip = "Новый спейс"
        addButton.target = self
        addButton.action = #selector(add)
        addButton.alphaValue = 0
        strip.addSubview(addButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let width = tabs.reduce(0) { $0 + width(of: $1.face) + Self.gap }
        return NSSize(width: width + Self.height, height: Self.height)
    }

    private var shown: [SpaceInfo] = []
    private var note: (text: String, space: String)?

    /// The running time beside another space's name.
    func note(_ text: String?, on space: String?) {
        let new = text.flatMap { text in space.map { (text: text, space: $0) } }
        guard new?.text != note?.text || new?.space != note?.space else { return }
        note = new
        show(shown, current: current)
    }

    func show(_ spaces: [SpaceInfo], current: String) {
        shown = spaces
        let moved = current != self.current && !self.current.isEmpty
        self.current = current
        tabs.forEach { $0.button.removeFromSuperview() }
        var inside: [TabFace] = []
        tabs = spaces.enumerated().map { index, space in
            let menu = NSMenu()
            menu.addItem(item("Переименовать…", #selector(rename(_:)), space.id))
            if spaces.count > 1 {
                menu.addItem(item("Удалить…", #selector(remove(_:)), space.id))
            }
            let button = TabButton(title: "", target: self, action: #selector(select(_:)))
            button.isBordered = false
            button.tag = index
            button.setAccessibilityLabel(space.name)
            if index < 9 { button.toolTip = "⌘\(index + 1)" }
            button.menu = menu
            button.isCurrent = space.id == current
            let name = note?.space == space.id && space.id != current
                ? "\(space.name) · \(note?.text ?? "")" : space.name
            let face = TabFace(name, space.id == current ? Palette.textPrimary : Palette.textSecondary)
            face.onMore = { [weak self] view in self?.popUp(index, from: view) }
            button.addSubview(face)
            strip.addSubview(button)
            let twin = TabFace(name, Palette.textPrimary)
            twin.onMore = face.onMore
            inside.append(twin)
            if space.id == current { plate.menu = menu }
            return (space.id, button, face, menu)
        }
        hovered = nil
        var x: CGFloat = 0
        plate.show(inside.map { face in
            let width = width(of: face)
            defer { x += width + Self.gap }
            return (face, NSRect(x: x, y: 0, width: width, height: Self.height))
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
            tab.button.layer?.cornerRadius = Self.height / 2
            tab.button.layer?.borderWidth = tab.id == id ? 2 : 0
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tab.button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            }
        }
    }

    override func layout() {
        super.layout()
        strip.frame = bounds
        var x: CGFloat = 0
        for tab in tabs {
            let width = width(of: tab.face)
            tab.button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
            tab.face.frame = tab.button.bounds
            x += width + Self.gap
        }
        addButton.frame = NSRect(x: x, y: 0, width: Self.height, height: Self.height)
        place(animated: false)
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        Glide.alpha(addButton, to: 1, law: Tuning.drag)
        hover(event)
    }

    override func mouseMoved(with event: NSEvent) { hover(event) }

    override func mouseExited(with event: NSEvent) {
        Glide.alpha(addButton, to: 0)
        setHovered(nil)
    }

    private func hover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHovered(tabs.firstIndex { $0.button.frame.contains(point) })
    }

    private func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        for (place, tab) in tabs.enumerated() {
            tab.face.isHovered = place == index
            tab.button.showsFill = place == index && tab.id != current
            plate.face(place)?.isHovered = place == index
        }
    }

    private func width(of face: TabFace) -> CGFloat {
        face.textWidth + 2 * Self.padding
    }

    private func place(animated: Bool) {
        var x: CGFloat = 0
        for tab in tabs {
            let width = width(of: tab.face)
            // The open tab is drawn by the glass.
            tab.face.alphaValue = tab.id == current ? 0 : 1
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

    private func popUp(_ index: Int, from view: NSView) {
        guard tabs.indices.contains(index) else { return }
        tabs[index].menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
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

/// A tab's name and its «⋯»; under the mouse the name melts into the dots.
private final class TabFace: NSView {
    var onMore: ((NSView) -> Void)?
    private let label = NSTextField(labelWithString: "")
    private let more = NSButton()
    private let fade = CAGradientLayer()

    var isHovered = false {
        didSet {
            needsLayout = true
            Glide.alpha(more, to: isHovered ? 1 : 0, law: Tuning.drag)
        }
    }

    var textWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 4 }

    init(_ name: String, _ color: NSColor) {
        super.init(frame: .zero)
        label.stringValue = name
        label.font = .systemFont(ofSize: 13)
        label.textColor = color
        label.wantsLayer = true
        addSubview(label)
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Действия")
        more.isBordered = false
        more.contentTintColor = color
        more.target = self
        more.action = #selector(showMore)
        more.alphaValue = 0
        addSubview(more)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        label.frame = NSRect(
            x: (bounds.width - textWidth) / 2, y: (bounds.height - height) / 2,
            width: textWidth, height: height
        )
        more.frame = NSRect(x: bounds.width - 22, y: (bounds.height - 16) / 2, width: 18, height: 16)
        guard isHovered else {
            label.layer?.mask = nil
            return
        }
        // Gone by where the dots begin.
        let end = max(0, more.frame.minX - label.frame.minX + 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = label.bounds
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: Double(max(0, end - 14) / textWidth)),
                          NSNumber(value: Double(min(1, end / textWidth)))]
        label.layer?.mask = fade
        CATransaction.commit()
    }

    /// Only the dots take clicks, and only while they show.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isHovered && hit === more ? hit : nil
    }

    @objc private func showMore() { onMore?(more) }
}

/// Never drags the window; a right click opens its menu (the toolbar would
/// otherwise take it). The open tab lets the mouse through to the glass.
private final class TabButton: NSButton {
    var isCurrent = false
    /// The soft fill under the mouse.
    var showsFill = false {
        didSet { needsDisplay = true }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard showsFill else { return }
        NSColor.quaternarySystemFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isCurrent ? nil : super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

/// Holds the tabs; clicks on nothing fall through to the glass.
private final class StripView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The same interactive glass the header buttons are made of. It draws every
/// tab's face, placed against its own movement, so the names stand still as
/// it slides.
private final class TabPlate: NSView {
    private let surface: NSView
    private let content = NSView()
    private var faces: [(face: TabFace, at: NSRect)] = []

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

    func show(_ tabs: [(TabFace, NSRect)]) {
        faces.forEach { $0.face.removeFromSuperview() }
        faces = tabs.map { (face: $0.0, at: $0.1) }
        faces.forEach { content.addSubview($0.face) }
        pin()
    }

    func face(_ index: Int) -> TabFace? {
        faces.indices.contains(index) ? faces[index].face : nil
    }

    private func pin() {
        for item in faces {
            item.face.frame = NSRect(
                x: item.at.minX - frame.minX, y: 0, width: item.at.width, height: bounds.height
            )
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        pin()
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = bounds.height / 2
        } else {
            surface.layer?.cornerRadius = bounds.height / 2
        }
        pin()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

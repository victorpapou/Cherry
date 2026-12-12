import AppKit
import YattFFIBindings
import YattUI

/// The spaces along the header, as tabs (owner 2026-12-12: «как в ноушене»).
/// A plate slides under the open one. Right click renames or deletes.
final class SpaceTabs: NSView {
    var onSelect: ((String) -> Void)?
    var onAdd: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onDelete: ((String) -> Void)?

    private let plate = NSView()
    private var tabs: [(id: String, button: NSButton)] = []
    private var current = ""
    private let addButton = NSButton()

    private static let height: CGFloat = 30
    private static let padding: CGFloat = 12
    private static let gap: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 8
        plate.layer?.cornerCurve = .continuous
        addSubview(plate)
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
            let button = NSButton(title: space.name, target: self, action: #selector(select(_:)))
            button.isBordered = false
            button.tag = index
            button.attributedTitle = NSAttributedString(
                string: space.name,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                    .foregroundColor: space.id == current ? Palette.textPrimary : Palette.textSecondary,
                ]
            )
            if index < 9 { button.toolTip = "⌘\(index + 1)" }
            let menu = NSMenu()
            menu.addItem(item("Переименовать…", #selector(rename(_:)), space.id))
            if spaces.count > 1 {
                menu.addItem(item("Удалить…", #selector(remove(_:)), space.id))
            }
            button.menu = menu
            addSubview(button)
            return (space.id, button)
        }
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
        var x: CGFloat = 0
        for tab in tabs {
            let width = tabWidth(tab.button)
            tab.button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
            x += width + Self.gap
        }
        addButton.frame = NSRect(x: x, y: 0, width: Self.height, height: Self.height)
        place(animated: false)
    }

    override func updateLayer() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tint()
    }

    private func tint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.layer?.backgroundColor = Palette.capsuleFill.cgColor
        }
    }

    private func tabWidth(_ button: NSButton) -> CGFloat {
        ceil(button.attributedTitle.size().width) + 2 * Self.padding
    }

    private func place(animated: Bool) {
        tint()
        var x: CGFloat = 0
        for tab in tabs {
            let width = tabWidth(tab.button)
            if tab.id == current {
                let frame = NSRect(x: x, y: 0, width: width, height: Self.height)
                if animated, window != nil {
                    plate.setFrameSize(frame.size)
                    Glide.origin(plate, to: frame.origin, spring: Tuning.slight)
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

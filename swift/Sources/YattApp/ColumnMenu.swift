import AppKit
import YattFFIBindings
import YattUI

/// Changing the columns of the open space: the header's right-click menu and
/// the «+» after the last column.
@MainActor
final class ColumnMenu: NSObject {
    private let store: BoardStore
    /// Pending edits reach the core before the columns are rebuilt.
    var willChange: (() -> Void)?

    private static let icons = [
        "tray", "hammer", "eyes", "checkmark.circle", "star", "flag",
        "bolt", "clock", "paperplane", "lightbulb", "ladybug", "archivebox",
    ]

    init(store: BoardStore) {
        self.store = store
    }

    func menu(for column: ColumnInfo, at index: Int, of count: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(item("Переименовать…") { [weak self] window in
            self?.ask("Название колонки", column.name, window) {
                try self?.store.updateColumn(column.id, name: $0, icon: column.icon)
            }
        })
        let icons = NSMenuItem(title: "Значок", action: nil, keyEquivalent: "")
        icons.submenu = NSMenu()
        for name in Self.icons {
            let choice = item("") { [weak self] _ in
                self?.perform { try self?.store.updateColumn(column.id, name: column.name, icon: name) }
            }
            choice.image = NSImage(systemSymbolName: name, accessibilityDescription: name)
            choice.state = name == column.icon ? .on : .off
            icons.submenu?.addItem(choice)
        }
        menu.addItem(icons)
        let done = item("Сюда уходят выполненные") { [weak self] _ in
            self?.perform { try self?.store.setDoneColumn(column.id) }
        }
        done.state = column.done ? .on : .off
        menu.addItem(done)
        let timer = item("Считать здесь время") { [weak self] _ in
            self?.perform { self?.store.trackColumn(column.id) }
        }
        timer.state = store.spaces.first { $0.id == store.currentSpace }?.tracked == column.id ? .on : .off
        menu.addItem(timer)
        menu.addItem(.separator())
        let left = item("Сдвинуть влево") { [weak self] _ in
            self?.perform { try self?.store.moveColumn(column.id, to: index - 1) }
        }
        left.isEnabled = index > 0
        menu.addItem(left)
        let right = item("Сдвинуть вправо") { [weak self] _ in
            self?.perform { try self?.store.moveColumn(column.id, to: index + 1) }
        }
        right.isEnabled = index + 1 < count
        menu.addItem(right)
        menu.addItem(.separator())
        menu.addItem(item("Добавить колонку…") { [weak self] in self?.add(in: $0) })
        let remove = item("Удалить колонку…") { [weak self] in self?.delete(column, in: $0) }
        remove.isEnabled = count > 1
        menu.addItem(remove)
        return menu
    }

    private var iconPopover: GlassMenu?

    /// The icons, in a popover under the column's own.
    func pickIcon(_ column: ColumnInfo, at anchor: NSView) {
        if iconPopover?.isOpen == true {
            iconPopover?.close()
            return
        }
        let grid = IconGrid(Self.icons, current: column.icon) { [weak self] name in
            self?.iconPopover?.close()
            self?.perform { try self?.store.updateColumn(column.id, name: column.name, icon: name) }
        }
        let popover = GlassMenu(content: grid, width: grid.frame.width, height: grid.frame.height)
        iconPopover = popover
        popover.toggle(anchor: anchor)
    }

    /// The column's settings: still to come (owner 2026-12-13).
    func settings(_ column: ColumnInfo, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Колонка «\(column.name)»"
        alert.informativeText = "Настройки в разработке."
        alert.addButton(withTitle: "Понятно")
        alert.beginSheetModal(for: window)
    }

    func add(in window: NSWindow) {
        ask("Новая колонка", "", window) { [weak self] in try self?.store.addColumn(name: $0) }
    }

    private func delete(_ column: ColumnInfo, in window: NSWindow) {
        let others = store.columns.filter { $0.id != column.id }
        let empty = store.snapshot(column.id).isEmpty
        let counted = store.spaces.first { $0.id == store.currentSpace }?.tracked == column.id
        let alert = NSAlert()
        alert.messageText = "Удалить колонку «\(column.name)»?"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        if !empty {
            alert.informativeText = "Задачи из неё переедут в колонку:"
            popup.addItems(withTitles: others.map(\.name))
            alert.accessoryView = popup
        }
        if counted {
            alert.informativeText = "Идущий здесь таймер остановится, время останется в записи. "
                + alert.informativeText
        }
        alert.addButton(withTitle: "Удалить")
        alert.addButton(withTitle: "Отмена")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let target = empty ? nil : others[max(popup.indexOfSelectedItem, 0)].id
            self?.perform { try self?.store.deleteColumn(column.id, moveTo: target) }
        }
    }

    private func ask(
        _ title: String, _ value: String, _ window: NSWindow, _ done: @escaping (String) throws -> Void
    ) {
        NamePrompt.ask(title, value, in: window) { [weak self] name in
            self?.perform { try done(name) }
        }
    }

    /// A refused change beeps (the timer's column cannot be removed yet).
    private func perform(_ change: () throws -> Void) {
        willChange?()
        do { try change() } catch { NSSound.beep() }
    }

    private func item(_ title: String, _ run: @escaping (NSWindow) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = run
        return item
    }

    @objc private func run(_ sender: NSMenuItem) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let run = sender.representedObject as? (NSWindow) -> Void else { return }
        run(window)
    }
}

/// A one-line question in a sheet.
@MainActor
enum NamePrompt {
    /// `symbol`: something new is being made, and its tile springs up.
    static func ask(
        _ title: String, _ value: String, in window: NSWindow, symbol: String? = nil,
        done: @escaping (String) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        var tile: NameTile?
        if let symbol {
            field.placeholderString = "Например, Работа"
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 24 + 16 + NameTile.side))
            let made = NameTile(symbol: symbol)
            made.frame.origin = NSPoint(x: (240 - NameTile.side) / 2, y: 24 + 16)
            box.addSubview(made)
            box.addSubview(field)
            tile = made
            alert.accessoryView = box
        } else {
            alert.accessoryView = field
        }
        alert.addButton(withTitle: "Готово")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { done(name) }
        }
        tile?.appear()
    }
}

/// The tile over a new name's field: a soft gradient square with a symbol.
private final class NameTile: NSView {
    static let side: CGFloat = 56

    init(symbol: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        let back = CAGradientLayer()
        back.frame = bounds
        back.colors = [NSColor.systemBlue.cgColor, NSColor.systemPurple.cgColor]
        back.startPoint = CGPoint(x: 0, y: 1)
        back.endPoint = CGPoint(x: 1, y: 0)
        back.cornerRadius = 15
        back.cornerCurve = .continuous
        layer?.addSublayer(back)
        let glyph = NSImageView(frame: bounds)
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 24, weight: .semibold))
        glyph.contentTintColor = .white
        addSubview(glyph)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Springs up once the sheet is on its way down.
    func appear() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        let dx = (0.5 - layer.anchorPoint.x) * bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * bounds.height
        var small = CATransform3DMakeTranslation(dx, dy, 0)
        small = CATransform3DScale(small, 0.3, 0.3, 1)
        small = CATransform3DTranslate(small, -dx, -dy, 0)
        let law = Motion.slow.bouncy3
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: small)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = law.mass
        spring.stiffness = law.stiffness
        spring.damping = law.damping
        spring.duration = spring.settlingDuration
        spring.beginTime = CACurrentMediaTime() + Motion.Time.fast
        spring.fillMode = .backwards
        layer.add(spring, forKey: "appear")
    }
}

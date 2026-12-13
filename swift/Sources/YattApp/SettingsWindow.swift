import AppKit
import YattFFIBindings

/// The settings window (phase 4c, port of v1 `settings.rs`): a system
/// window with a tab switcher (`NSTabViewController`, toolbar style); today
/// one tab, «Помидор»: the durations pop-ups, «длинный перерыв после
/// каждой», the two auto-start switches and the working column (owner
/// phase 4c). The values come from `Core.settings()`; every change goes
/// through `SetTimerSettings` / `SetWorkingColumn`.
/// How subtasks are tied to their parent (owner 2026-12-13: two to live
/// with and choose from).
enum TreeStyle: String, CaseIterable {
    case corner, lines, dots, elbows

    static let key = "yatt.treeStyle"
    static var current: TreeStyle {
        UserDefaults.standard.string(forKey: key).flatMap(TreeStyle.init) ?? .corner
    }

    var title: String {
        switch self {
        case .corner: "Уголок на последней"
        case .lines: "Только полосы"
        case .dots: "Точки"
        case .elbows: "Только уголки"
        }
    }
}

private final class TreeCard: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        TaskImages.continuous(bounds, 14).fill()
    }
}

/// One choice: a tiny task list drawn with its lines, the name under it, and
/// the accent ring around the one in use.
final class TreeTile: NSButton {
    let style: TreeStyle
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(chosen)
        }
    }

    init(_ style: TreeStyle) {
        self.style = style
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(style.title)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 128).isActive = true
        heightAnchor.constraint(equalToConstant: 128).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func drawFocusRingMask() {
        TaskImages.continuous(picture, 12).fill()
    }

    override var focusRingMaskBounds: NSRect { picture }

    /// Opaque: the pieces of a line overlap.
    private static let lineInk = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.42 : 0.74, alpha: 1)
    }

    private var picture: NSRect { NSRect(x: 4, y: 4, width: bounds.width - 8, height: 100) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        TaskImages.continuous(picture, 12).fill()
        let ring = chosen ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.1)
        ring.setStroke()
        let edge = TaskImages.continuous(chosen ? picture.insetBy(dx: -2, dy: -2) : picture.insetBy(dx: 0.5, dy: 0.5), chosen ? 14 : 12)
        edge.lineWidth = chosen ? 3 : 1
        edge.stroke()

        // A task, two under it with one more under the first.
        let depths = [0, 1, 2, 1]
        let widths: [CGFloat] = [54, 42, 30, 36]
        func boxFrame(_ row: Int) -> NSRect {
            NSRect(x: picture.minX + 14 + CGFloat(depths[row]) * 18, y: picture.minY + 14 + CGFloat(row) * 21, width: 10, height: 10)
        }
        for (row, depth) in depths.enumerated() {
            let box = boxFrame(row)
            NSColor.tertiaryLabelColor.setStroke()
            TaskImages.continuous(box.insetBy(dx: 0.5, dy: 0.5), 3).stroke()
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: NSRect(x: box.maxX + 6, y: box.midY - 2.5, width: widths[row], height: 5), xRadius: 2.5, yRadius: 2.5).fill()
            guard depth > 0, let parent = (0..<row).last(where: { depths[$0] == depth - 1 }) else { continue }
            let x = box.minX - 13
            let y = box.midY
            let top = boxFrame(parent).maxY + 2
            let last = !depths[(row + 1)...].prefix { $0 >= depth }.contains(depth)
            let line = NSBezierPath()
            line.lineWidth = 1
            line.lineCapStyle = .round
            Self.lineInk.setStroke()
            if style == .dots {
                Self.lineInk.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)).fill()
                continue
            }
            line.move(to: NSPoint(x: x, y: style == .elbows ? y - 7 : top))
            if style == .lines {
                line.line(to: NSPoint(x: x, y: y))
            } else if style == .elbows || last {
                line.line(to: NSPoint(x: x, y: y - 3))
                line.curve(to: NSPoint(x: x + 3, y: y), controlPoint1: NSPoint(x: x, y: y - 1), controlPoint2: NSPoint(x: x + 1, y: y))
                line.line(to: NSPoint(x: box.minX - 3, y: y))
            } else {
                line.line(to: NSPoint(x: x, y: y))
                line.line(to: NSPoint(x: box.minX - 3, y: y))
            }
            line.stroke()
        }

        let name = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 8))
    }
}

@MainActor
final class SettingsWindow {
    var onTimerSettings: ((TimerSettings) -> Void)?
    var onWorkingColumn: ((ColumnId) -> Void)?

    private let window: NSWindow
    private let tabViewController = NSTabViewController()

    // v1 settings.rs `LENGTHS` (the usual minutes; the current one is added
    // when unusual).
    private static let workMinutes: [UInt32] = [15, 20, 25, 30, 40, 45, 50, 60, 90]
    private static let shortBreakMinutes: [UInt32] = [3, 5, 10, 15]
    private static let longBreakMinutes: [UInt32] = [10, 15, 20, 30]
    private static let everyValues: [UInt32] = [2, 3, 4, 5, 6, 7, 8]

    private let workPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shortBreakPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let longBreakPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let everyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let autoBreakSwitch = NSSwitch()
    private let autoWorkSwitch = NSSwitch()
    private let columnPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let treeTiles = TreeStyle.allCases.map { TreeTile($0) }

    private var current = TimerSettings(
        workSecs: 25 * 60,
        shortBreakSecs: 5 * 60,
        longBreakSecs: 15 * 60,
        longBreakEvery: 4,
        autoStartBreaks: true,
        autoStartWork: false
    )

    init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let tab = NSTabViewItem(viewController: makePomodoroTab())
        tab.label = "Помидор"
        tab.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Помидор")
        tabViewController.addTabViewItem(tab)
        let look = NSTabViewItem(viewController: makeLookTab())
        look.label = "Вид"
        look.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Вид")
        tabViewController.addTabViewItem(look)
        tabViewController.tabStyle = .toolbar
        window.contentViewController = tabViewController

        window.title = "Настройки"
        window.styleMask = [.titled, .closable]
        window.setFrameAutosaveName("YattSettingsWindow")
        window.isReleasedWhenClosed = false

        workPopup.target = self
        workPopup.action = #selector(settingsChanged)
        shortBreakPopup.target = self
        shortBreakPopup.action = #selector(settingsChanged)
        longBreakPopup.target = self
        longBreakPopup.action = #selector(settingsChanged)
        everyPopup.target = self
        everyPopup.action = #selector(settingsChanged)
        autoBreakSwitch.target = self
        autoBreakSwitch.action = #selector(settingsChanged)
        autoWorkSwitch.target = self
        autoWorkSwitch.action = #selector(settingsChanged)
        columnPopup.target = self
        columnPopup.action = #selector(columnChanged)
        for tile in treeTiles {
            tile.target = self
            tile.action = #selector(treeChanged)
        }
    }

    /// Refreshes the controls from `Core.settings()` and shows the window.
    func show(settings: TimerSettings, workingColumn: ColumnId, locked: Bool = false) {
        current = settings
        // A cycle under way is not to be set up.
        for control in [workPopup, shortBreakPopup, longBreakPopup, everyPopup, autoBreakSwitch, autoWorkSwitch] as [NSControl] {
            control.isEnabled = !locked
            control.toolTip = locked ? "Идёт помидор: остановите его, чтобы настроить" : nil
        }
        fill(
            popup: workPopup,
            minutes: Self.workMinutes,
            currentMinutes: settings.workSecs / 60
        )
        fill(
            popup: shortBreakPopup,
            minutes: Self.shortBreakMinutes,
            currentMinutes: settings.shortBreakSecs / 60
        )
        fill(
            popup: longBreakPopup,
            minutes: Self.longBreakMinutes,
            currentMinutes: settings.longBreakSecs / 60
        )
        fillEvery(current: settings.longBreakEvery)
        autoBreakSwitch.state = settings.autoStartBreaks ? .on : .off
        autoWorkSwitch.state = settings.autoStartWork ? .on : .off

        columnPopup.removeAllItems()
        for column in ColumnId.all {
            columnPopup.addItem(withTitle: column.presentation.title)
        }
        columnPopup.selectItem(at: ColumnId.all.firstIndex(of: workingColumn) ?? 0)

        markTiles()

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Tab construction

    private func makePomodoroTab() -> NSViewController {
        let rows: [(String, NSView)] = [
            ("Работа", workPopup),
            ("Короткий перерыв", shortBreakPopup),
            ("Длинный перерыв", longBreakPopup),
            ("Длинный перерыв после каждой", everyPopup),
            ("Перерыв стартует сам", autoBreakSwitch),
            ("Работа стартует сама", autoWorkSwitch),
            ("Рабочая колонка", columnPopup),
        ]
        return makeTab(rows)
    }

    private func makeTab(_ rows: [(String, NSView)]) -> NSViewController {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 12
        column.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        for (title, control) in rows {
            let label = NSTextField(labelWithString: title)
            label.widthAnchor.constraint(equalToConstant: 210).isActive = true
            let row = NSStackView(views: [label, control])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            // Every control starts at the same x: one column of values.
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
            column.addArrangedSubview(row)
        }
        let container = NSView()
        container.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: container.topAnchor),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let viewController = NSViewController()
        viewController.view = container
        // Each tab is as tall as what it holds.
        viewController.preferredContentSize = container.fittingSize
        return viewController
    }

    /// A grouped card with a picture of every kind of line, as Radian and
    /// Rex show their choices (owner 2026-12-13).
    private func makeLookTab() -> NSViewController {
        let heading = NSTextField(labelWithString: "Линии подзадач")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let tiles = NSStackView(views: treeTiles)
        tiles.orientation = .horizontal
        tiles.spacing = 10
        let card = TreeCard()
        card.addSubview(tiles)
        let container = NSView()
        container.addSubview(heading)
        container.addSubview(card)
        for view in [heading, card, tiles] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            heading.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            card.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            tiles.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            tiles.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            tiles.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            tiles.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        ])
        let viewController = NSViewController()
        viewController.view = container
        // Each tab is as tall as what it holds.
        viewController.preferredContentSize = container.fittingSize
        return viewController
    }

    private func markTiles() {
        for tile in treeTiles { tile.chosen = tile.style == .current }
    }

    /// A pop-up of minutes: the usual lengths plus the current one if
    /// unusual (v1 `minute_titles`).
    private func fill(popup: NSPopUpButton, minutes: [UInt32], currentMinutes: UInt32) {
        var values = minutes
        if !values.contains(currentMinutes) {
            values.append(currentMinutes)
            values.sort()
        }
        popup.removeAllItems()
        for value in values {
            popup.addItem(withTitle: "\(value) мин")
            popup.lastItem?.representedObject = Int(value)
        }
        popup.selectItem(at: values.firstIndex(of: currentMinutes).map { Int($0) } ?? 0)
    }

    private func fillEvery(current: UInt32) {
        everyPopup.removeAllItems()
        for value in Self.everyValues {
            everyPopup.addItem(withTitle: "\(value)-й")
            everyPopup.lastItem?.representedObject = Int(value)
        }
        let clamped = min(max(current, 2), 8)
        everyPopup.selectItem(at: Self.everyValues.firstIndex(of: clamped).map { Int($0) } ?? 2)
    }

    // MARK: - Actions

    @objc private func settingsChanged() {
        var next = current
        next.workSecs = (selected(workPopup) ?? current.workSecs / 60) * 60
        next.shortBreakSecs = (selected(shortBreakPopup) ?? current.shortBreakSecs / 60) * 60
        next.longBreakSecs = (selected(longBreakPopup) ?? current.longBreakSecs / 60) * 60
        next.longBreakEvery = UInt32(
            (everyPopup.selectedItem?.representedObject as? Int) ?? Int(current.longBreakEvery)
        )
        next.autoStartBreaks = autoBreakSwitch.state == .on
        next.autoStartWork = autoWorkSwitch.state == .on
        current = next
        onTimerSettings?(next)
    }

    @objc private func columnChanged() {
        let index = columnPopup.indexOfSelectedItem
        guard index >= 0, index < ColumnId.all.count else { return }
        onWorkingColumn?(ColumnId.all[index])
    }

    @objc private func treeChanged(_ sender: TreeTile) {
        UserDefaults.standard.set(sender.style.rawValue, forKey: TreeStyle.key)
        markTiles()
        // The boards on screen take it at once.
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        NSApp.windows.compactMap(\.contentView).forEach(redraw)
    }

    private func selected(_ popup: NSPopUpButton) -> UInt32? {
        (popup.selectedItem?.representedObject as? Int).map(UInt32.init)
    }
}

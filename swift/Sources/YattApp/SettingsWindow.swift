import AppKit
import YattUI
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

/// One choice: the list as it really looks, at half size — the board's own
/// metrics, colours and line shapes — with the name under it and the accent
/// ring around the one in use.
final class TreeTile: NSButton {
    let style: TreeStyle
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(chosen)
        }
    }

    private static let height: CGFloat = 114

    init(_ style: TreeStyle) {
        self.style = style
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(style.title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    override func drawFocusRingMask() {
        TaskImages.continuous(picture, 10).fill()
    }

    override var focusRingMaskBounds: NSRect { picture }

    private var picture: NSRect { NSRect(x: 3, y: 3, width: bounds.width - 6, height: 92) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        TaskImages.continuous(picture, 10).fill()
        let ring = chosen ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.1)
        ring.setStroke()
        let edge = TaskImages.continuous(chosen ? picture.insetBy(dx: -1.5, dy: -1.5) : picture.insetBy(dx: 0.5, dy: 0.5), chosen ? 11.5 : 10)
        edge.lineWidth = chosen ? 2.5 : 1
        edge.stroke()
        drawList()

        let name = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 5))
    }

    /// A task with two under it and one more under the first, in the board's
    /// own points, drawn at half size.
    private func drawList() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let depths = [0, 1, 2, 1]
        let titles = ["Задача", "Подзадача", "Глубже", "Ещё одна"]
        let pitch = Typography.taskLineHeight + Layout.rowSpacing
        let step = Layout.nestingStep
        let box = Layout.checkboxSize
        let font = NSFont.systemFont(ofSize: Typography.taskSize)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: (picture.midX - 33).rounded(), y: picture.minY + 2)
        context.scaleBy(x: 0.5, y: 0.5)

        func centre(_ row: Int) -> CGFloat { pitch * (CGFloat(row) + 0.5) }
        for (row, depth) in depths.enumerated() {
            let frame = NSRect(x: CGFloat(depth) * step, y: centre(row) - box / 2, width: box, height: box)
            Palette.checkboxOffFill.setFill()
            TaskImages.continuous(frame, Layout.checkboxRadius).fill()
            Palette.checkboxOffBorder.setStroke()
            let inset = Layout.checkboxBorderWidth / 2
            let border = TaskImages.continuous(frame.insetBy(dx: inset, dy: inset), Layout.checkboxRadius - inset)
            border.lineWidth = Layout.checkboxBorderWidth
            border.stroke()
            let text = NSAttributedString(string: titles[row], attributes: [.font: font, .foregroundColor: Palette.textPrimary])
            text.draw(at: NSPoint(x: frame.maxX + 8, y: centre(row) - text.size().height / 2))

            guard depth > 0, let parent = (0..<row).last(where: { depths[$0] == depth - 1 }),
                  let path = ColumnTextView.treePath(
                      style,
                      parentX: CGFloat(depth - 1) * step + box / 2,
                      endX: CGFloat(depth) * step - 8,
                      startY: centre(parent) + Typography.taskLineHeight / 2 + 2.5,
                      centerY: centre(row),
                      last: !depths[(row + 1)...].prefix { $0 >= depth }.contains(depth)
                  )
            else { continue }
            context.setStrokeColor(Palette.opaqueTreeLine().cgColor)
            // The hairline keeps its real weight at half size.
            context.setLineWidth(Layout.treeLineWidth * 2)
            context.setLineCap(.round)
            context.addPath(path)
            context.strokePath()
        }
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
        let pomodoro = makePomodoroTab()
        let tab = NSTabViewItem(viewController: pomodoro)
        tab.label = "Помидор"
        tab.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Помидор")
        tabViewController.addTabViewItem(tab)
        let look = NSTabViewItem(viewController: makeLookTab(size: pomodoro.preferredContentSize))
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
    /// Rex show their choices (owner 2026-12-13), two by two, in a window that
    /// keeps the size of the other tab.
    private func makeLookTab(size: NSSize) -> NSViewController {
        let rows = stride(from: 0, to: treeTiles.count, by: 2).map { start in
            let row = NSStackView(views: Array(treeTiles[start..<min(start + 2, treeTiles.count)]))
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            return row
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.spacing = 8
        let card = TreeCard()
        card.addSubview(grid)
        let container = NSView()
        container.addSubview(card)
        for view in [card, grid] + rows { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size.width),
            container.heightAnchor.constraint(equalToConstant: size.height),
            card.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            grid.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            grid.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            grid.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
        ] + rows.map { $0.widthAnchor.constraint(equalTo: grid.widthAnchor) })
        let viewController = NSViewController()
        viewController.view = container
        viewController.preferredContentSize = size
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

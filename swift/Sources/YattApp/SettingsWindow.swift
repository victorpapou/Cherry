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
        TaskImages.continuous(bounds, 12).fill()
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

    static let size = NSSize(width: 148, height: 104)

    init(_ style: TreeStyle) {
        self.style = style
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        title = ""
        isBordered = false
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(style.title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func drawFocusRingMask() {
        TaskImages.continuous(picture, 14).fill()
    }

    override var focusRingMaskBounds: NSRect { picture }

    private var picture: NSRect { NSRect(x: 4, y: 4, width: bounds.width - 8, height: 78) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        TaskImages.continuous(picture, 14).fill()
        let ring = chosen ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.1)
        ring.setStroke()
        let edge = TaskImages.continuous(chosen ? picture.insetBy(dx: -2, dy: -2) : picture.insetBy(dx: 0.5, dy: 0.5), chosen ? 16 : 14)
        edge.lineWidth = chosen ? 3 : 1
        edge.stroke()
        drawList()

        let name = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 6))
    }

    /// Opaque: the pieces of a line overlap.
    private static let lineInk = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.42 : 0.74, alpha: 1)
    }

    /// A task with two under it and one more under the first, without words:
    /// the board's own box, step and line shapes, shrunk together.
    private func drawList() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let depths = [0, 1, 2, 1]
        let widths: [CGFloat] = [62, 48, 34, 42]
        let side: CGFloat = 9
        let k = side / Layout.checkboxSize
        let box = Layout.checkboxSize
        let step = Layout.nestingStep
        let pitch = 17 / k
        context.saveGState()
        defer { context.restoreGState() }
        // Centred: two steps in, a box, a gap and the longest word.
        let width = (step * 2 + box) * k + 6 + widths[2]
        context.translateBy(x: (picture.midX - width / 2).rounded(), y: picture.minY + 10)
        context.scaleBy(x: k, y: k)

        func centre(_ row: Int) -> CGFloat { CGFloat(row) * pitch + box / 2 }
        for (row, depth) in depths.enumerated() {
            let frame = NSRect(x: CGFloat(depth) * step, y: centre(row) - box / 2, width: box, height: box)
            NSColor.tertiaryLabelColor.setStroke()
            let border = TaskImages.continuous(frame.insetBy(dx: 0.5 / k, dy: 0.5 / k), Layout.checkboxRadius - 0.5 / k)
            border.lineWidth = 1 / k
            border.stroke()
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            let bar = NSRect(x: frame.maxX + 6 / k, y: centre(row) - 2.5 / k, width: widths[row] / k, height: 5 / k)
            NSBezierPath(roundedRect: bar, xRadius: 2.5 / k, yRadius: 2.5 / k).fill()
            guard depth > 0, let parent = (0..<row).last(where: { depths[$0] == depth - 1 }),
                  let path = ColumnTextView.treePath(
                      style,
                      parentX: CGFloat(depth - 1) * step + box / 2,
                      endX: CGFloat(depth) * step - 8,
                      startY: centre(parent) + box / 2 + 2,
                      centerY: centre(row),
                      last: !depths[(row + 1)...].prefix { $0 >= depth }.contains(depth)
                  )
            else { continue }
            context.saveGState()
            context.setStrokeColor(Self.lineInk.cgColor)
            // One point on screen, whatever the shrink.
            context.setLineWidth(1 / k)
            context.setLineCap(.round)
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
        }
    }
}

/// The row of choices: it scrolls sideways in its card, as Rex's app icons
/// do, fading where there is more.
final class TileStrip: NSScrollView {
    private let fade = CAGradientLayer()

    init(tiles: [TreeTile]) {
        super.init(frame: .zero)
        let row = NSView(frame: NSRect(
            x: 0, y: 0,
            width: CGFloat(tiles.count) * (TreeTile.size.width + 6) + 14, height: TreeTile.size.height
        ))
        for (index, tile) in tiles.enumerated() {
            tile.frame.origin = NSPoint(x: 10 + CGFloat(index) * (TreeTile.size.width + 6), y: 0)
            row.addSubview(tile)
        }
        documentView = row
        drawsBackground = false
        hasHorizontalScroller = false
        verticalScrollElasticity = .none
        wantsLayer = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = fade
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        refade()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        refade()
    }

    private func refade() {
        guard let documentView, bounds.width > 0 else { return }
        let offset = contentView.bounds.minX
        let edge = NSNumber(value: Double(min(28 / bounds.width, 0.4)))
        let solid = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.colors = [offset > 1 ? clear : solid, solid, solid, offset + bounds.width < documentView.frame.width - 1 ? clear : solid]
        fade.locations = [0, edge, NSNumber(value: 1 - edge.doubleValue), 1]
        CATransaction.commit()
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
    private static let width: CGFloat = 540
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
        // The one in use is in sight.
        if let tile = treeTiles.first(where: \.chosen) { tile.scrollToVisible(tile.bounds.insetBy(dx: -28, dy: 0)) }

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
            column.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            container.widthAnchor.constraint(equalToConstant: Self.width),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let viewController = NSViewController()
        viewController.view = container
        // The other tab takes this size too.
        viewController.preferredContentSize = container.fittingSize
        return viewController
    }

    /// A titled card with a picture of every kind of line, as Rex shows its
    /// choices (owner 2026-12-13), in a window that keeps the size of the
    /// other tab.
    private func makeLookTab(size: NSSize) -> NSViewController {
        let heading = NSTextField(labelWithString: "Линии подзадач")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let strip = TileStrip(tiles: treeTiles)
        let card = TreeCard()
        card.addSubview(strip)
        let container = NSView()
        container.addSubview(heading)
        container.addSubview(card)
        for view in [heading, card, strip] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size.width),
            container.heightAnchor.constraint(equalToConstant: size.height),
            heading.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            heading.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            card.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            strip.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            strip.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            strip.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: TreeTile.size.height),
        ])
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

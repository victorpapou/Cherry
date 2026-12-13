import AppKit
import SwiftUI
import YattFFIBindings
import YattUI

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

/// The app's look: the system's, or held light or dark.
enum AppTheme: String, CaseIterable {
    case system, light, dark

    static let key = "yatt.theme"
    static var current: AppTheme {
        UserDefaults.standard.string(forKey: key).flatMap(AppTheme.init) ?? .system
    }

    var title: String {
        switch self {
        case .system: "Как в системе"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }

    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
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

    /// Radian's preview tile, measured off the owner's picture: 156 × 56
    /// on a grey backdrop, a white sheet set in from the top left and
    /// running off the other two sides, the name under it.
    static let size = NSSize(width: 164, height: 95)
    private static let radius: CGFloat = 11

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
        TaskImages.continuous(picture, Self.radius).fill()
    }

    override var focusRingMaskBounds: NSRect { picture }

    private var picture: NSRect { NSRect(x: 4, y: 4, width: 156, height: 56) }

    private static func shade(_ light: CGFloat, _ dark: CGFloat) -> NSColor {
        NSColor(name: nil) {
            NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        }
    }

    private static let backdropTop = shade(0.44, 0.27)
    private static let backdropBottom = shade(0.49, 0.31)
    private static let sheetFill = shade(1, 0.14)

    override func draw(_ dirtyRect: NSRect) {
        let plate = TaskImages.continuous(picture, Self.radius)
        NSGraphicsContext.saveGraphicsState()
        plate.addClip()
        NSGradient(colors: [Self.backdropTop, Self.backdropBottom])?.draw(in: picture, angle: 90)
        let sheet = NSRect(x: picture.minX + 8, y: picture.minY + 8, width: picture.width, height: picture.height)
        let paper = TaskImages.continuous(sheet, 9)
        Self.sheetFill.setFill()
        paper.fill()
        NSColor.black.withAlphaComponent(0.45).setStroke()
        TaskImages.continuous(sheet.insetBy(dx: -0.25, dy: -0.25), 9.25).stroke()
        drawList(on: sheet)
        // The list goes on below: it fades into the sheet.
        let fade = NSRect(x: sheet.minX, y: picture.maxY - 9, width: picture.maxX - sheet.minX, height: 9)
        NSGradient(colors: [Self.sheetFill.withAlphaComponent(0), Self.sheetFill])?.draw(in: fade, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        let edge = TaskImages.continuous(picture.insetBy(dx: 0.5, dy: 0.5), Self.radius - 0.5)
        edge.lineWidth = 1
        edge.stroke()
        if chosen {
            NSColor.controlAccentColor.setStroke()
            let ring = TaskImages.continuous(picture.insetBy(dx: -3, dy: -3), Self.radius + 3)
            ring.lineWidth = 2
            ring.stroke()
        }

        let name = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 18 - name.size().height / 2))
    }

    /// Opaque: the pieces of a line overlap.
    private static let lineInk = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.48 : 0.7, alpha: 1)
    }

    /// A list with subtasks, without words: the board's own proportions
    /// (box, step, row pitch, line shapes), shrunk together and drawn bold
    /// like a cartoon. It runs past the bottom of the plate.
    private func drawList(on sheet: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // The second subtask is the last one: the corner shows there.
        let depths = [0, 1, 1, 0, 1, 1]
        let widths: [CGFloat] = [220, 170, 130, 190, 200, 140]
        let box = Layout.checkboxSize
        let step = Layout.nestingStep
        let pitch = Typography.taskLineHeight + Layout.rowSpacing
        let k: CGFloat = 0.4
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: sheet.minX + 10, y: sheet.minY + 4)
        context.scaleBy(x: k, y: k)

        func centre(_ row: Int) -> CGFloat { CGFloat(row) * pitch + box / 2 }
        let lines = CGMutablePath()
        defer {
            context.setStrokeColor(Self.lineInk.cgColor)
            // A point and a half on screen, whatever the shrink.
            context.setLineWidth(1 / k)
            context.setLineCap(.round)
            context.addPath(lines)
            context.strokePath()
        }
        for (row, depth) in depths.enumerated() {
            let frame = NSRect(x: CGFloat(depth) * step, y: centre(row) - box / 2, width: box, height: box)
            // The first subtask is done, to show the list alive.
            let done = row == 1
            if done {
                NSColor.controlAccentColor.setFill()
                TaskImages.continuous(frame, Layout.checkboxRadius).fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: frame.minX + 4, y: frame.midY + 0.5))
                tick.line(to: NSPoint(x: frame.minX + 7, y: frame.midY + 3.5))
                tick.line(to: NSPoint(x: frame.minX + 12, y: frame.midY - 3))
                tick.lineWidth = 2.2
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                NSColor.white.setStroke()
                tick.stroke()
            } else {
                NSColor.tertiaryLabelColor.setStroke()
                let border = TaskImages.continuous(frame.insetBy(dx: 0.5 / k, dy: 0.5 / k), Layout.checkboxRadius - 0.5 / k)
                border.lineWidth = 1 / k
                border.stroke()
            }
            NSColor.labelColor.withAlphaComponent(done ? 0.09 : 0.17).setFill()
            let bar = NSRect(x: frame.maxX + 8, y: centre(row) - 4.5, width: widths[row], height: 9)
            NSBezierPath(roundedRect: bar, xRadius: 4.5, yRadius: 4.5).fill()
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
            lines.addPath(path)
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
            width: CGFloat(tiles.count) * (TreeTile.size.width + 6) + 10, height: TreeTile.size.height
        ))
        for (index, tile) in tiles.enumerated() {
            tile.frame.origin = NSPoint(x: 8 + CGFloat(index) * (TreeTile.size.width + 6), y: 0)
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

private struct TreePictures: NSViewRepresentable {
    let choose: () -> Void

    @MainActor
    final class Coordinator: NSObject {
        var tiles: [TreeTile] = []
        var choose: () -> Void = {}

        @objc func pick(_ sender: TreeTile) {
            UserDefaults.standard.set(sender.style.rawValue, forKey: TreeStyle.key)
            mark()
            choose()
        }

        func mark() {
            for tile in tiles { tile.chosen = tile.style == .current }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TileStrip {
        let coordinator = context.coordinator
        coordinator.choose = choose
        coordinator.tiles = TreeStyle.allCases.map { TreeTile($0) }
        for tile in coordinator.tiles {
            tile.target = coordinator
            tile.action = #selector(Coordinator.pick(_:))
        }
        coordinator.mark()
        let strip = TileStrip(tiles: coordinator.tiles)
        // The one in use is in sight.
        DispatchQueue.main.async {
            if let tile = coordinator.tiles.first(where: \.chosen) {
                tile.scrollToVisible(tile.bounds.insetBy(dx: -28, dy: 0))
            }
        }
        return strip
    }

    func updateNSView(_ view: TileStrip, context: Context) { context.coordinator.mark() }
}

/// What the pages show and change.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var work: UInt32 = 25
    @Published var shortBreak: UInt32 = 5
    @Published var longBreak: UInt32 = 15
    @Published var every: UInt32 = 4
    @Published var autoBreak = true
    @Published var autoWork = false
    @Published var column = ""
    @Published var locked = false
    @Published var autoMoveDone = true
    @Published var sound = PomodoroNotifications.playsSound
    @Published var theme = AppTheme.current
    @Published var page = Page.general
    var columns: [(id: String, title: String)] = []
    var onTimer: () -> Void = {}
    var onColumn: (String) -> Void = { _ in }
    var onAutoMove: (Bool) -> Void = { _ in }

    enum Page: String, CaseIterable {
        case general, pomodoro, look

        var title: String {
            switch self {
            case .general: "Общие"
            case .pomodoro: "Помидор"
            case .look: "Вид"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .pomodoro: "timer"
            case .look: "paintbrush.fill"
            }
        }

        var tint: Color {
            switch self {
            case .general: .gray
            case .pomodoro: .red
            case .look: .blue
            }
        }
    }
}

private struct PageIcon: View {
    let page: SettingsModel.Page

    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(page.tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Radian's rows and cards (owner 2026-12-13: one to one), under square
/// tabs, an icon over its name.
private enum Radian {
    static let row: CGFloat = 42
    static let inset: CGFloat = 12
    /// Measured off the owner's Radian picture, as the row and insets are.
    static let radius: CGFloat = 16

    static func dynamic(_ light: CGFloat, _ dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) {
            NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }

    static let ground = dynamic(0.902, 0.13)
    static let card = dynamic(0.965, 0.175)
    static let tab = NSSize(width: 80, height: 52)
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radian.radius, style: .continuous)
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                    }
                    row
                }
            }
        }
        .background(Radian.card, in: shape)
        // The hairline lies just outside the fill, round the same centre.
        .overlay(
            RoundedRectangle(cornerRadius: Radian.radius + 1, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                .padding(-1)
        )
    }
}

/// The pop-up's knob, measured off the owner's picture: an upright oval
/// with a hairline, two short chevrons in it.
private struct PopUpKnob: View {
    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.045))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
            .overlay(
                Path { path in
                    path.addLines([CGPoint(x: 5, y: 8.5), CGPoint(x: 8, y: 6), CGPoint(x: 11, y: 8.5)])
                    path.addLines([CGPoint(x: 5, y: 11.5), CGPoint(x: 8, y: 14), CGPoint(x: 11, y: 11.5)])
                }
                .stroke(Color.primary.opacity(0.52), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            )
            .frame(width: 16, height: 20)
    }
}

private struct Row<Control: View>: View {
    let title: String
    @ViewBuilder var control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            control
        }
        .font(.system(size: 13))
        .padding(.horizontal, Radian.inset)
        .frame(height: Radian.row)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var hovered: SettingsModel.Page?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsModel.Page.allCases, id: \.self, content: tab)
            }
            // As the space tabs: one glass plate rides to the tab in use.
            .background(alignment: .leading) {
                let at = CGFloat(SettingsModel.Page.allCases.firstIndex(of: model.page) ?? 0)
                Color.clear
                    .frame(width: Radian.tab.width, height: Radian.tab.height)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .offset(x: at * (Radian.tab.width + 4))
                    .animation(.interpolatingSpring(stiffness: 710, damping: 42), value: model.page)
            }
            .padding(.top, 8)
            .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 20) {
                switch model.page {
                case .general: general
                case .pomodoro: pomodoro
                case .look: look
                }
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Radian.ground)
        .ignoresSafeArea()
    }

    private func tab(_ page: SettingsModel.Page) -> some View {
        let chosen = model.page == page
        return Button {
            model.page = page
        } label: {
            VStack(spacing: 4) {
                PageIcon(page: page)
                Text(page.title)
                    .font(.system(size: 11, weight: chosen ? .semibold : .medium))
                    .foregroundStyle(chosen ? .primary : .secondary)
            }
            .frame(width: Radian.tab.width, height: Radian.tab.height)
            // The one under the pointer is grey.
            .background(
                Color.primary.opacity(!chosen && hovered == page ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) {
                if inside { hovered = page } else if hovered == page { hovered = nil }
            }
        }
    }

    private func menu<T: Hashable>(
        _ title: String, _ value: Binding<T>, _ options: [T], name: @escaping (T) -> String
    ) -> some View {
        Row(title) {
            // Radian's pop-up: the value, then a small round chevron.
            Menu {
                Picker(title, selection: value) {
                    ForEach(options, id: \.self) { Text(name($0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text(name(value.wrappedValue))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    PopUpKnob()
                }
                // 11 to the card's edge, as above and below the knob.
                .padding(.trailing, -1)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(model.locked && model.page == .pomodoro && title != "Рабочая колонка" ? 0.4 : 1)
        }
    }

    private func minutes(_ title: String, _ value: Binding<UInt32>, _ usual: [UInt32]) -> some View {
        menu(title, value, Set(usual).union([value.wrappedValue]).sorted()) { "\($0) мин" }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        Row(title) {
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func bound<T>(_ path: ReferenceWritableKeyPath<SettingsModel, T>) -> Binding<T> {
        Binding(get: { model[keyPath: path] }, set: { model[keyPath: path] = $0; model.onTimer() })
    }

    private var general: some View {
        Card {
            menu("Тема", Binding(get: { model.theme }, set: {
                model.theme = $0
                UserDefaults.standard.set($0.rawValue, forKey: AppTheme.key)
                $0.apply()
            }), AppTheme.allCases) { $0.title }
            toggle("Отмеченная задача уезжает в «Готово»", Binding(
                get: { model.autoMoveDone }, set: { model.autoMoveDone = $0; model.onAutoMove($0) }
            ))
        }
    }

    @ViewBuilder private var pomodoro: some View {
        Group {
            Card {
                minutes("Работа", bound(\.work), [15, 20, 25, 30, 40, 45, 50, 60, 90])
                minutes("Короткий перерыв", bound(\.shortBreak), [3, 5, 10, 15])
                minutes("Длинный перерыв", bound(\.longBreak), [10, 15, 20, 30])
                menu("Длинный перерыв после каждой", bound(\.every), Array(2...8)) { "\($0)-й" }
            }
            Card {
                toggle("Перерыв стартует сам", bound(\.autoBreak))
                toggle("Работа стартует сама", bound(\.autoWork))
                toggle("Звук в конце фазы", Binding(get: { model.sound }, set: {
                    model.sound = $0
                    UserDefaults.standard.set($0, forKey: PomodoroNotifications.soundKey)
                }))
            }
        }
        .disabled(model.locked)
        Card {
            menu(
                "Рабочая колонка",
                Binding(get: { model.column }, set: { model.column = $0; model.onColumn($0) }),
                model.columns.map(\.id)
            ) { id in model.columns.first { $0.id == id }?.title ?? id }
        }
        if model.locked {
            Text("Идёт помидор: остановите его, чтобы настроить")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, Radian.inset).padding(.top, -12)
        }
    }

    private var look: some View {
        Card {
            Row("Линии подзадач") { EmptyView() }
            TreePictures {
                // The boards on screen take it at once.
                func redraw(_ view: NSView) {
                    view.needsDisplay = true
                    view.subviews.forEach(redraw)
                }
                NSApp.windows.compactMap(\.contentView).forEach(redraw)
            }
            .frame(height: TreeTile.size.height)
            .padding(.top, 8)
        }
    }
}

/// The settings window: the values come from `Core.settings()`; every change
/// goes through `SetTimerSettings` / `SetWorkingColumn`.
@MainActor
final class SettingsWindow {
    var onTimerSettings: ((TimerSettings) -> Void)?
    var onWorkingColumn: ((ColumnId) -> Void)?
    var onAutoMoveDone: ((Bool) -> Void)?

    let model = SettingsModel()
    let window: NSWindow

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
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingController(rootView: SettingsView(model: model).frame(width: 480, height: 500))
        // One size for every page.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 480, height: 500))
        window.title = "Настройки"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()

        model.onTimer = { [weak self] in self?.timerChanged() }
        model.onAutoMove = { [weak self] in self?.onAutoMoveDone?($0) }
        model.onColumn = { [weak self] value in
            if let column = ColumnId.all.first(where: { $0.value == value }) {
                self?.onWorkingColumn?(column)
            }
        }
    }

    /// Refreshes the controls from `Core.settings()` and shows the window.
    func show(settings: TimerSettings, workingColumn: ColumnId, autoMoveDone: Bool = true, locked: Bool = false) {
        current = settings
        model.work = settings.workSecs / 60
        model.shortBreak = settings.shortBreakSecs / 60
        model.longBreak = settings.longBreakSecs / 60
        model.every = min(max(settings.longBreakEvery, 2), 8)
        model.autoBreak = settings.autoStartBreaks
        model.autoWork = settings.autoStartWork
        model.autoMoveDone = autoMoveDone
        model.sound = PomodoroNotifications.playsSound
        model.columns = ColumnId.all.map { ($0.value, $0.presentation.title) }
        model.column = workingColumn.value
        // A cycle under way is not to be set up.
        model.locked = locked

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func timerChanged() {
        var next = current
        next.workSecs = model.work * 60
        next.shortBreakSecs = model.shortBreak * 60
        next.longBreakSecs = model.longBreak * 60
        next.longBreakEvery = model.every
        next.autoStartBreaks = model.autoBreak
        next.autoStartWork = model.autoWork
        current = next
        onTimerSettings?(next)
    }
}

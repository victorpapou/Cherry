import AppKit
import SwiftUI
import UniformTypeIdentifiers
import YattFFIBindings
import YattUI

/// How subtasks are tied to their parent (owner 2026-12-13: two to live
/// with and choose from).
enum TreeStyle: String, CaseIterable {
    case corner, lines, dots, elbows, off

    static let key = "yatt.treeStyle"
    static var current: TreeStyle {
        UserDefaults.standard.string(forKey: key).flatMap(TreeStyle.init) ?? .corner
    }

    var title: String {
        switch self {
        case .corner: "Дерево"
        case .lines: "Полосы"
        case .dots: "Точки"
        case .elbows: "Уголки"
        case .off: "Ничего"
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

    static let size = NSSize(width: 90, height: 82)
    /// How much the board's own sizes, taken 12 pt to the box, shrink here.
    /// The lines are 1.5 pt whatever this is (owner 2026-12-13).
    private static let shrink: CGFloat = 0.8
    /// The plate's corner (owner 2026-12-13).
    static let radius: CGFloat = 10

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

    private var picture: NSRect { NSRect(x: 4, y: 4, width: bounds.width - 8, height: 56) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        TaskImages.continuous(picture, Self.radius).fill()
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        TaskImages.continuous(picture.insetBy(dx: 0.5, dy: 0.5), Self.radius - 0.5).stroke()
        if chosen {
            Palette.accent.setStroke()
            let ring = TaskImages.continuous(picture.insetBy(dx: -3, dy: -3), Self.radius + 3)
            ring.lineWidth = 2
            ring.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        TaskImages.continuous(picture.insetBy(dx: 1, dy: 1), Self.radius - 1).addClip()
        drawList()
        NSGraphicsContext.restoreGraphicsState()

        let name = NSAttributedString(string: style.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 7))
    }

    /// Opaque: the pieces of a line overlap.
    private static let lineInk = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.42 : 0.74, alpha: 1)
    }

    /// A task with two under it and one more under the first, without words:
    /// the board's own box, step and line shapes, shrunk together.
    private func drawList() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let depths = [0, 1, 1]
        let side: CGFloat = 12
        let k = side / Layout.checkboxSize
        let box = Layout.checkboxSize
        let step = Layout.nestingStep
        let pitch = 18 / k
        context.saveGState()
        defer { context.restoreGState() }
        let inset: CGFloat = 11
        // More room on the left than on top (owner 2026-12-13).
        let lead: CGFloat = 28
        context.translateBy(x: picture.minX, y: picture.minY)
        context.scaleBy(x: Self.shrink, y: Self.shrink)
        context.translateBy(x: lead, y: inset)
        // Every word runs on to the plate's edge.
        let right = picture.width / Self.shrink / k
        context.scaleBy(x: k, y: k)

        func centre(_ row: Int) -> CGFloat { CGFloat(row) * pitch + box / 2 }
        let lines = CGMutablePath()
        defer {
            context.setStrokeColor(Self.lineInk.cgColor)
            // One point on screen, whatever the shrink.
            context.setLineWidth(1.5 / Self.shrink / k)
            context.setLineCap(.round)
            context.addPath(lines)
            if style == .dots {
                context.setFillColor(Self.lineInk.cgColor)
                context.fillPath()
            } else {
                context.strokePath()
            }
        }
        for (row, depth) in depths.enumerated() {
            let frame = NSRect(x: CGFloat(depth) * step, y: centre(row) - box / 2, width: box, height: box)
            // The chosen picture shows its subtasks done.
            if chosen, depth > 0, row < 2 {
                Palette.accent.setFill()
                TaskImages.continuous(frame, Layout.checkboxRadius).fill()
                // The tick is the lines' own weight.
                CheckboxView.drawTick(in: frame, flipped: true, width: 1.5 / Self.shrink / k)
            } else {
                // One ink for the boxes and the tree.
                Self.lineInk.setStroke()
                let border = TaskImages.continuous(frame.insetBy(dx: 0.75 / Self.shrink / k, dy: 0.75 / Self.shrink / k), Layout.checkboxRadius - 0.75 / Self.shrink / k)
                border.lineWidth = 1.5 / Self.shrink / k
                border.stroke()
            }
            let start = frame.maxX + 6 / k
            let bar = NSRect(x: start, y: centre(row) - 3 / k, width: right - start, height: 6 / k)
            // Only the words fade, all along one line: boxes and tree stay whole.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bar, xRadius: 3 / k, yRadius: 3 / k).addClip()
            let ink = NSColor.labelColor
            NSGradient(colorsAndLocations:
                // Down to 30 %, not to nothing.
                (ink.withAlphaComponent(0.05), 0), (ink.withAlphaComponent(0.044), 0.25),
                (ink.withAlphaComponent(0.033), 0.5), (ink.withAlphaComponent(0.021), 0.75),
                (ink.withAlphaComponent(0.015), 1)
            )?.draw(
                // From the foot of the box furthest right to the plate's edge.
                from: NSPoint(x: step + box, y: 0), to: NSPoint(x: right - lead / k, y: 0),
                options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
            )
            NSGraphicsContext.restoreGraphicsState()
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
            width: CGFloat(tiles.count) * TreeTile.size.width + 16, height: TreeTile.size.height
        ))
        for (index, tile) in tiles.enumerated() {
            tile.frame.origin = NSPoint(x: 8 + CGFloat(index) * TreeTile.size.width, y: 0)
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
    /// Only here so the tiles repaint when it changes.
    let accent: AccentChoice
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

    func updateNSView(_ view: TileStrip, context: Context) {
        context.coordinator.mark()
        context.coordinator.tiles.forEach { $0.needsDisplay = true }
    }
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
    @Published var soundName = PomodoroNotifications.soundName
    @Published var theme = AppTheme.current
    @Published var accent = AccentChoice.current
    @Published var page = Page.general
    @Published var spaces: [Space] = []
    var onSpaceName: (String, String) -> Void = { _, _ in }
    var onSpaceColor: (String, UInt8) -> Void = { _, _ in }
    var onSpaceIcon: (String, String) -> Void = { _, _ in }
    var onSpaceAccent: (String, Bool) -> Void = { _, _ in }

    struct Space: Identifiable {
        let id: String
        var name: String
        var color: UInt8
        var icon: String
        var accent: Bool
    }
    var columns: [(id: String, title: String)] = []
    var onTimer: () -> Void = {}
    var onColumn: (String) -> Void = { _ in }
    var onAutoMove: (Bool) -> Void = { _ in }
    var onCheckUpdates: () -> Void = {}

    enum Page: String, CaseIterable {
        case general, pomodoro, look, spaces

        var title: String {
            switch self {
            case .general: "Общие"
            case .pomodoro: "Помидор"
            case .look: "Доска"
            case .spaces: "Спейсы"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .pomodoro: "timer"
            case .look: "paintbrush.fill"
            case .spaces: "square.stack.fill"
            }
        }

        var tint: Color {
            switch self {
            case .general: .gray
            case .pomodoro: .red
            case .look: .blue
            case .spaces: .purple
            }
        }
    }
}


private struct PageIcon: View {
    let page: SettingsModel.Page
    /// Goes up each time the page is picked; the picture inside answers.
    let picked: Int

    var body: some View {
        symbol
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(page.tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            // The plate swells and settles; it stays where it is.
            .keyframeAnimator(initialValue: 1.0, trigger: picked) { plate, scale in
                plate.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(1.22, duration: 0.18, spring: .snappy)
                SpringKeyframe(1.0, duration: 0.45, spring: .bouncy)
            }
    }

    /// SF Symbols' own bounce.
    private var symbol: some View {
        Image(systemName: page.symbol).symbolEffect(.bounce, value: picked)
    }
}

/// Radian's rows and cards (owner 2026-12-13: one to one), under square
/// tabs, an icon over its name.
private enum Radian {
    static let row: CGFloat = 42
    /// Between islands, as in Radian (21 pt off the owner's picture).
    static let gap: CGFloat = 21
    /// A row is 12 in from the card, its labels 4 more (owner 2026-12-13).
    static let inset: CGFloat = 12
    static let labelInset: CGFloat = 2
    /// Measured off the owner's Radian picture, as the row and insets are.
    static let radius: CGFloat = 16

    static func dynamic(_ light: CGFloat, _ dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) {
            NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }

    static let ground = dynamic(0.902, 0.13)
    /// A wash over the frosted ground, so the desk shows through the islands.
    static let card = Color(nsColor: NSColor(name: nil) {
        NSColor.white.withAlphaComponent($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.06 : 0.8)
    })
    static let tab = NSSize(width: 80, height: 52)
}

/// What a work phase shuts off. During work things can be added, not taken
/// away; the whole switch still turns off, at the price of the run.
private struct BlockingSettings: View {
    @ObservedObject var blocker: Blocker
    let locked: Bool
    @State private var site = ""
    @State private var trusted = AccessibilityEnforcer.trusted
    /// The permission is given in the system's settings: looked at until then.
    private let look = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private static let grow = Animation.smooth(duration: Motion.Time.normal)

    var body: some View {
        VStack(alignment: .leading, spacing: Radian.gap) {
            Titled("Блокировка") {
                Card {
                    row("Не пускать на сайты и в приложения") {
                        Toggle("", isOn: Binding(
                            get: { blocker.rules.enabled },
                            set: { on in change { $0.enabled = on } }
                        )).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
            if blocker.rules.enabled {
                Group {
                    if !trusted {
                        Card {
                            row("Нужен доступ в системе") {
                                Button("Открыть настройки", action: ask).buttonStyle(Plate())
                            }
                        }
                    }
                    Group {
                        Card {
                            ForEach(blocker.rules.sites, id: \.self) { name in
                                row(name) { remove { $0.sites.removeAll { $0 == name } } }
                            }
                            row("Сайт") {
                                TextField("домен и ↩", text: $site)
                                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                                    .onSubmit(addSite)
                            }
                        }
                        Card {
                            ForEach(blocker.rules.apps, id: \.self) { id in
                                row(Self.name(id)) { remove { $0.apps.removeAll { $0 == id } } }
                            }
                            row("Приложение") { Button("Добавить…", action: addApp).buttonStyle(Plate()) }
                        }
                    }
                    .disabled(!trusted)
                    .opacity(trusted ? 1 : 0.4)
                }
                .transition(.opacity)
            }
        }
        .animation(Self.grow, value: blocker.rules)
        .animation(Self.grow, value: trusted)
        .onReceive(look) { _ in
            let now = AccessibilityEnforcer.trusted
            if now != trusted { withAnimation(Self.grow) { trusted = now } }
        }
        if blocker.rules.enabled, locked {
            Text("Выключите блокировку во время работы, и таймер сбросится")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func change(_ edit: @escaping (inout BlockRules) -> Void) {
        withAnimation(Self.grow) { blocker.change(edit) }
    }

    private func ask() {
        AccessibilityEnforcer.ask()
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }

    private func row(_ title: String, @ViewBuilder _ tail: () -> some View) -> some View {
        HStack {
            Text(title).lineLimit(1).padding(.horizontal, Radian.labelInset)
            Spacer(minLength: 8)
            tail()
        }
        .padding(.horizontal, Radian.inset)
        .frame(minHeight: Radian.row)
    }

    private func remove(_ edit: @escaping (inout BlockRules) -> Void) -> some View {
        Button { change(edit) } label: { Image(systemName: "xmark") }
            .buttonStyle(.plain).foregroundStyle(.secondary).disabled(locked)
    }

    private func addSite() {
        let name = site.trimmingCharacters(in: .whitespaces).lowercased()
        site = ""
        guard name.contains("."), !blocker.rules.sites.contains(name) else { return }
        change { $0.sites.append(name) }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier,
              id != Bundle.main.bundleIdentifier, !blocker.rules.apps.contains(id) else { return }
        change { $0.apps.append(id) }
    }

    private static func name(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?
            .deletingPathExtension().lastPathComponent ?? id
    }
}

extension View {
    /// Every island of the settings: its wash, its clip, its hairline.
    fileprivate func island() -> some View {
        let shape = RoundedRectangle(cornerRadius: Radian.radius, style: .continuous)
        return background(Radian.card, in: shape)
            // Rows coming and going stay within the island.
            .clipShape(shape)
            // The hairline lies just outside the fill, round the same centre.
            .overlay(
                RoundedRectangle(cornerRadius: Radian.radius + 1, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                    .padding(-1)
            )
    }
}

/// The button in a row, as Radian's «Check Now».
private struct Plate: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // Concentric with the island: 7 above, below and beside.
        let shape = RoundedRectangle(cornerRadius: Radian.radius - 7, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: Radian.row - 14)
            .background(Color.primary.opacity(configuration.isPressed ? 0.13 : 0.07), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.07)))
            .contentShape(shape)
            .padding(.trailing, 7 - Radian.inset)
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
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
        .island()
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

/// A card under its section's name, set on the rows' text line.
private struct Titled<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, Radian.inset + Radian.labelInset)
            VStack(alignment: .leading, spacing: Radian.gap) { content }
        }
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
        HStack(spacing: 0) {
            Text(title).padding(.horizontal, Radian.labelInset)
            Spacer(minLength: 8)
            control
        }
        .font(.system(size: 13))
        .padding(.horizontal, Radian.inset)
        .frame(height: Radian.row)
    }
}

/// A space's name, set on ⏎ or as the field is left.
private struct SpaceName: View {
    let name: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        TextField("Название", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .focused($typing)
            .onSubmit(done)
            .onChange(of: typing) { _, now in if !now { done() } }
            .onAppear {
                text = name
                // The page does not open with a name picked out.
                DispatchQueue.main.async { typing = false }
            }
            .onDisappear(perform: done)
    }

    private func done() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { text = name } else if trimmed != name { commit(trimmed) }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var hovered: SettingsModel.Page?
    @State private var picks: [SettingsModel.Page: Int] = [:]

    /// Over the tabs, down to the page, and the soft foot.
    private static let above: CGFloat = 46
    private static var header: CGFloat { above + Radian.tab.height + 28 }
    private static let foot: CGFloat = 24
    /// Air under the last card at the end of the scroll.
    private static let tail: CGFloat = 96
    private static let side: CGFloat = 24

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Radian.gap) {
                switch model.page {
                case .general: general
                case .pomodoro: pomodoro
                case .look: look
                case .spaces: spaces
                }
            }
            // Islands grow and give way, never jump.
            .animation(.smooth(duration: Motion.Time.normal), value: agents)
            .padding(.horizontal, Self.side)
            .padding(.top, Self.header)
            .padding(.bottom, Self.tail)
        }
        .scrollIndicators(.never)
        // Each page starts at its top.
        .id(model.page)
        // The soft edges of the note: the page melts under the tabs and at
        // the foot.
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.header - 24)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.foot)
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 4) {
                ForEach(SettingsModel.Page.allCases, id: \.self, content: tab)
            }
            // As the space tabs: one glass plate rides to the tab in use.
            .background(alignment: .leading) {
                let at = CGFloat(SettingsModel.Page.allCases.firstIndex(of: model.page) ?? 0)
                Color.clear
                    .frame(width: Radian.tab.width, height: Radian.tab.height)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .offset(x: at * (Radian.tab.width + 4))
                    .animation(
                        .interpolatingSpring(
                            stiffness: Motion.fast.stiffness, damping: Motion.fast.eased.damping
                        ),
                        value: model.page
                    )
            }
            .padding(.top, Self.above)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Color(nsColor: Palette.spaceAccent ?? model.accent.color))
        .ignoresSafeArea()
    }

    private func tab(_ page: SettingsModel.Page) -> some View {
        let chosen = model.page == page
        return Button {
            model.page = page
            picks[page, default: 0] += 1
        } label: {
            VStack(spacing: 4) {
                PageIcon(page: page, picked: picks[page] ?? 0)
                Text(page.title)
                    .font(.system(size: 13, weight: chosen ? .semibold : .medium))
                    .foregroundStyle(chosen ? .primary : .secondary)
            }
            // More air over the icon than under the name.
            .padding(.top, 3)
            .frame(width: Radian.tab.width, height: Radian.tab.height)
            // The one under the pointer is grey.
            .background(
                Color.primary.opacity(!chosen && hovered == page ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                HStack(spacing: 0) {
                    Text(name(value.wrappedValue))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, Radian.labelInset)
                    PopUpKnob()
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(model.locked && model.page == .pomodoro && !["Рабочая колонка", "Мелодия"].contains(title) || title == "Мелодия" && !model.sound ? 0.4 : 1)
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

    @AppStorage(FocusMode.key) private var focusOn = false
    @AppStorage(FocusMode.autoKey) private var focusAuto = false
    @AppStorage(SwipeScrollView.key) private var swipeSpaces = true
    @State private var agents = UserDefaults.standard.bool(forKey: AgentSocket.key)
    @State private var copied = ""

    private func copy(_ text: String, shown: String = "") -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = text
        } label: {
            HStack(spacing: 8) {
                if !shown.isEmpty { Text(shown).foregroundStyle(.secondary).lineLimit(1) }
                SwapIcon(symbol: copied == text ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var general: some View {
        Group {
            Titled("Задачи") {
                Card {
                    toggle("Отмеченная задача уезжает в «Готово»", Binding(
                        get: { model.autoMoveDone }, set: { model.autoMoveDone = $0; model.onAutoMove($0) }
                    ))
                }
            }
            Titled("Спейсы") {
                SwipeDemo(on: swipeSpaces)
                    .frame(height: 120)
                    .island()
                    .opacity(swipeSpaces ? 1 : 0.4)
                Card { toggle("Листать спейсы свайпом за край", $swipeSpaces) }
            }
            Titled("Фокус (ADHD)") {
                Card {
                    toggle("Маленькое окно с одной задачей", Binding(get: { focusOn }, set: {
                                focusOn = $0
                                NotificationCenter.default.post(name: FocusMode.changed, object: nil)
                            }))
                    toggle("Включать на помидоре", $focusAuto)
                }
            }
            Titled("Агенты") {
                Card {
                    toggle("Доступ для агентов (MCP)", Binding(get: { agents }, set: {
                        let on = $0
                        agents = on
                        UserDefaults.standard.set(on, forKey: AgentSocket.key)
                        copied = ""
                        NotificationCenter.default.post(name: AgentSocket.changed, object: nil)
                    }))
                    if agents {
                        Row("Адрес сервера") { copy(AgentHTTP.address, shown: AgentHTTP.address) }
                        Row("Команда для Claude Code") {
                            copy("claude mcp add --transport http yatt \(AgentHTTP.address)")
                        }
                    }
                }
            }
            Titled("Приложение") {
                Card {
                    Row("Версия") {
                        Text(AppVersion.display)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Row("Обновления") {
                        Button("Проверить обновления…") { model.onCheckUpdates() }
                            .buttonStyle(Plate())
                    }
                }
            }
        }
    }

    @ViewBuilder private var pomodoro: some View {
        // The main thing on this page comes first.
        if let blocker = Blocker.current {
            BlockingSettings(blocker: blocker, locked: model.locked)
        }
        Group {
            Titled("Длительность") {
                Card {
                    minutes("Работа", bound(\.work), [15, 20, 25, 30, 40, 45, 50, 60, 90])
                    minutes("Короткий перерыв", bound(\.shortBreak), [3, 5, 10, 15])
                    minutes("Длинный перерыв", bound(\.longBreak), [10, 15, 20, 30])
                    menu("Длинный перерыв после каждой", bound(\.every), Array(2...8)) { "\($0)-й" }
                }
            }
            Titled("Фазы") {
                Card {
                    toggle("Перерыв стартует сам", bound(\.autoBreak))
                    toggle("Работа стартует сама", bound(\.autoWork))
                }
            }
        }
        .disabled(model.locked)
        // Not the timer's own: may be changed while it runs.
        Titled("Звук") {
            Card {
                toggle("Звук в конце фазы", Binding(get: { model.sound }, set: {
                    model.sound = $0
                    UserDefaults.standard.set($0, forKey: PomodoroNotifications.soundKey)
                }))
                menu("Мелодия", Binding(get: { model.soundName }, set: {
                    model.soundName = $0
                    UserDefaults.standard.set($0, forKey: PomodoroNotifications.soundNameKey)
                    // Heard as it is picked.
                    NSSound(named: $0)?.play()
                }), PomodoroNotifications.sounds) { $0 }
                .disabled(!model.sound)
            }
        }
        Titled("Учёт времени") {
            Card {
                menu(
                    "Рабочая колонка",
                    Binding(get: { model.column }, set: { model.column = $0; model.onColumn($0) }),
                    model.columns.map(\.id)
                ) { id in model.columns.first { $0.id == id }?.title ?? "—" }
            }
        }
        if model.locked {
            Text("Идёт помидор: остановите его, чтобы настроить")
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, Radian.inset + Radian.labelInset).padding(.top, -8)
        }
    }

    private var spaces: some View {
        ForEach($model.spaces) { $space in
            let id = space.id
            Titled(space.name) {
                Card {
                    Row("Название") {
                        SpaceName(name: space.name) { name in
                            space.name = name
                            model.onSpaceName(id, name)
                        }
                    }
                    Row("Значок") {
                        HStack(spacing: 0) {
                            ForEach(SpaceIcons.all, id: \.self) { sign in
                                Button {
                                    space.icon = sign
                                    model.onSpaceIcon(id, sign)
                                } label: {
                                    Image(systemName: sign)
                                        .font(.system(size: 11))
                                        .frame(width: 22, height: 24)
                                        .background(
                                            Color.primary.opacity(space.icon == sign ? 0.12 : 0),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Row("Цвет") {
                        HStack(spacing: 7) {
                            ForEach(0..<SpacePalette.count, id: \.self) { number in
                                let color = UInt8(number)
                                Button {
                                    space.color = color
                                    model.onSpaceColor(id, color)
                                } label: {
                                    Circle()
                                        .fill(Color(nsColor: SpacePalette.color(color) ?? .systemGray))
                                        .frame(width: 14, height: 14)
                                        .padding(3)
                                        .overlay(Circle().strokeBorder(
                                            Color.primary.opacity(space.color == color ? 0.55 : 0), lineWidth: 1.5))
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(SpacePalette.names[number])
                            }
                        }
                    }
                    Row("Акцент цветом спейса") {
                        Toggle("Акцент цветом спейса", isOn: Binding(get: { space.accent }, set: {
                            space.accent = $0
                            model.onSpaceAccent(id, $0)
                        }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .tint(Color(nsColor: SpacePalette.color(space.color) ?? .systemGray))
                    }
                }
            }
        }
    }

    @ViewBuilder private var look: some View {
        Titled("Оформление") {
            Card {
                menu("Тема", Binding(get: { model.theme }, set: {
                    model.theme = $0
                    UserDefaults.standard.set($0.rawValue, forKey: AppTheme.key)
                    $0.apply()
                }), AppTheme.allCases) { $0.title }
                Row("Акцент") { swatches }
            }
        }
        Titled("Вложенные") {
            Card {
                TreePictures(accent: model.accent) {
                    // The boards on screen take it at once.
                    func redraw(_ view: NSView) {
                        view.needsDisplay = true
                        view.subviews.forEach(redraw)
                    }
                    NSApp.windows.compactMap(\.contentView).forEach(redraw)
                }
                .frame(height: TreeTile.size.height)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
    }

    private var swatches: some View {
        HStack(spacing: 7) {
            ForEach(AccentChoice.allCases, id: \.self) { choice in
                Button {
                    model.accent = choice
                    UserDefaults.standard.set(choice.rawValue, forKey: AccentChoice.key)
                    // Everything painted in it already redraws on this.
                    NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
                } label: {
                    Circle()
                        .fill(choice == .system
                            ? AnyShapeStyle(AngularGradient(
                                colors: [.blue, .purple, .pink, .red, .orange, .yellow, .green, .blue],
                                center: .center))
                            : AnyShapeStyle(Color(nsColor: choice.color)))
                        .frame(width: 14, height: 14)
                        .padding(3)
                        .overlay(Circle().strokeBorder(
                            Color.primary.opacity(model.accent == choice ? 0.55 : 0), lineWidth: 1.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(model.accent == choice ? .isSelected : [])
            }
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
    var onCheckUpdates: (() -> Void)?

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
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingController(rootView: SettingsView(model: model).frame(width: 420, height: 580))
        // One size for every page.
        host.sizingOptions = []
        // The glass is the window's own view, the pages lie over it: put
        // behind them from SwiftUI it stayed a flat grey. Beside them, not
        // round them: inside it the controls turn vibrant, and under the
        // page's soft-edge mask the off switch loses its track.
        let ground = NSView()
        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        for view in [glass, host.view] {
            view.frame = ground.bounds
            view.autoresizingMask = [.width, .height]
            ground.addSubview(view)
        }
        let frame = NSViewController()
        frame.view = ground
        frame.addChild(host)
        window.contentViewController = frame
        window.setContentSize(NSSize(width: 420, height: 580))
        window.title = "Настройки"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // As the note's own window: the lights set in and down.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        // The desk shows through, frosted.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.center()

        model.onTimer = { [weak self] in self?.timerChanged() }
        model.onAutoMove = { [weak self] in self?.onAutoMoveDone?($0) }
        model.onColumn = { [weak self] value in
            if let column = ColumnId.all.first(where: { $0.value == value }) {
                self?.onWorkingColumn?(column)
            }
        }
        model.onCheckUpdates = { [weak self] in self?.onCheckUpdates?() }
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
        model.soundName = PomodoroNotifications.soundName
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

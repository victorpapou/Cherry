import AppKit
import SwiftUI
import UniformTypeIdentifiers
import YattFFIBindings
import CherryUI

/// How subtasks are tied to their parent (owner 2026-12-13: two to live
/// with and choose from).
enum TreeStyle: String, CaseIterable {
    case corner, lines, dots, elbows, off

    static let key = "cherry.treeStyle"
    static var current: TreeStyle {
        UserDefaults.standard.string(forKey: key).flatMap(TreeStyle.init) ?? .corner
    }

    var title: String {
        switch self {
        case .corner: L10n.Tree.corner
        case .lines: L10n.Tree.lines
        case .dots: L10n.Tree.dots
        case .elbows: L10n.Tree.elbows
        case .off: L10n.Tree.none
        }
    }
}

/// The app's look: the system's, or held light or dark.
enum AppTheme: String, CaseIterable {
    case system, light, dark

    static let key = "cherry.theme"
    static var current: AppTheme {
        UserDefaults.standard.string(forKey: key).flatMap(AppTheme.init) ?? .system
    }

    var title: String {
        switch self {
        case .system: L10n.Theme.system
        case .light: L10n.Theme.light
        case .dark: L10n.Theme.dark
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

/// One choice in a row of pictures: a plate, the name under it and the
/// accent ring around the one in use. What is on the plate, and what the
/// pick changes, is the subclass's.
class ChoiceTile: NSButton {
    /// The pick's whole motion, as the board's checkbox's (owner 2026-12-18):
    /// the ring grows, the subtasks' boxes take the fill, the tick is
    /// written.
    private static let changeLength: CFTimeInterval = 0.32
    private var change: (from: Bool, start: CFTimeInterval)?
    private var frames: Frames?

    var chosen = false {
        didSet {
            setAccessibilityValue(chosen)
            guard chosen != oldValue else { return }
            needsDisplay = true
            // Reduce Motion lets the ring stand at once, as everywhere.
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            change = (from: oldValue, start: CACurrentMediaTime())
            runFrames()
        }
    }

    /// One step of the pick, read while it runs: the fill and the ring
    /// follow the board's fill step, the tick is written on the board's pen
    /// step. `1, 1, 1` once it has settled.
    private func motion() -> (fill: CGFloat, tick: CGFloat, ring: CGFloat) {
        // At rest only the chosen one wears the ring and the done boxes;
        // the rest stand as plain previews (owner 2026-12-18).
        guard let change else { return chosen ? (1, 1, 1) : (0, 0, 0) }
        let t = CACurrentMediaTime() - change.start
        func eased(_ t: Double) -> CGFloat {
            let p = min(1, max(0, t))
            return 1 - pow(1 - p, 3)
        }
        guard t < Self.changeLength else {
            self.change = nil
            return chosen ? (1, 1, 1) : (0, 0, 0)
        }
        let p = eased(t / 0.11)
        let tick = eased((t - 0.035) / 0.14)
        let ring = eased(t / 0.16)
        return change.from ? (1 - p, 1 - tick, 1 - ring) : (p, tick, ring)
    }

    /// Whether a subclass's own motion still needs frames.
    var isMoving: Bool { false }

    func runFrames() {
        guard frames == nil else { return }
        frames = Frames { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            guard let change = self.change else {
                guard !self.isMoving else { return }
                self.frames?.stop()
                self.frames = nil
                return
            }
            if CACurrentMediaTime() - change.start >= Self.changeLength + 0.05 {
                self.change = nil
            }
        }
    }

    static let size = NSSize(width: 90, height: 82)
    /// The plate's corner: a task card's (owner 2026-12-23).
    static let radius = Layout.cardRadius
    /// The air at the plate's sides, within the tile.
    class var sideInset: CGFloat { 4 }

    private let name: String

    init(name: String) {
        self.name = name
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        title = ""
        isBordered = false
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Whether the settings hold this one now.
    var isCurrent: Bool { false }
    /// Puts this one into the settings.
    func pick() {}
    /// Paints the plate, already clipped to it.
    func drawPicture(in picture: NSRect, fill: CGFloat, tick: CGFloat) {}

    override var isFlipped: Bool { true }

    override func drawFocusRingMask() {
        TaskImages.continuous(picture, Self.radius).fill()
    }

    override var focusRingMaskBounds: NSRect { picture }

    var picture: NSRect {
        NSRect(x: Self.sideInset, y: 4, width: bounds.width - Self.sideInset * 2, height: 56)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        TaskImages.continuous(picture, Self.radius).fill()
        let pick = motion()
        // The ring grows into its place and fades in; at rest it stands
        // exactly where it always stood (owner 2026-12-18).
        if pick.ring > 0 {
            Palette.accent.withAlphaComponent(pick.ring).setStroke()
            let out = 3 * pick.ring + 0.5 * (1 - pick.ring)
            let ring = TaskImages.continuous(picture.insetBy(dx: -out, dy: -out), Self.radius + out)
            ring.lineWidth = 2
            ring.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        TaskImages.continuous(picture, Self.radius).addClip()
        drawPicture(in: picture, fill: pick.fill, tick: pick.tick)
        NSGraphicsContext.restoreGraphicsState()
        // The edge lies just outside the plate, on the island's wash, as the
        // rows' lines do. It gives way to the ring, never doubling it.
        if pick.ring < 1 {
            // A border, as the islands': a whole point. Rules are thinner.
            let width = Layout.divider
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current?.cgContext.setAlpha(1 - pick.ring)
            Metrics.lineInk.setStroke()
            let edge = TaskImages.continuous(picture.insetBy(dx: -width / 2, dy: -width / 2), Self.radius + width / 2)
            edge.lineWidth = width
            edge.stroke()
        }

        let name = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        name.draw(at: NSPoint(x: bounds.midX - name.size().width / 2, y: picture.maxY + 7))
    }
}

/// The list as it really looks, at half size: the board's own metrics,
/// colours and line shapes.
final class TreeTile: ChoiceTile {
    let style: TreeStyle
    /// How much the board's own sizes, taken 12 pt to the box, shrink here.
    /// The lines are 1.5 pt whatever this is (owner 2026-12-13).
    private static let shrink: CGFloat = 0.8

    init(_ style: TreeStyle) {
        self.style = style
        super.init(name: style.title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isCurrent: Bool { style == .current }
    override func pick() { UserDefaults.standard.set(style.rawValue, forKey: TreeStyle.key) }

    /// Opaque: the pieces of a line overlap.
    private static let lineInk = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.42 : 0.74, alpha: 1)
    }

    /// A task with two under it and one more under the first, without words:
    /// the board's own box, step and line shapes, shrunk together.
    override func drawPicture(in picture: NSRect, fill: CGFloat, tick: CGFloat) {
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
            // The chosen picture shows its subtasks done: the fill arrives
            // and the tick is written, as the board's own checkbox does
            // (owner 2026-12-18).
            if depth > 0, row < 2, fill > 0 {
                Palette.accent.withAlphaComponent(fill).setFill()
                TaskImages.continuous(frame, Layout.checkboxRadius).fill()
                // The tick is the lines' own weight.
                CheckboxView.drawTick(in: frame, flipped: true, progress: tick, width: 1.5 / Self.shrink / k)
            }
            // The outline stands wherever no fill covers the box: the
            // parent keeps it whole, a subtask keeps it until the fill
            // arrives (owner 2026-12-18).
            if !(depth > 0 && row < 2) || fill < 1 {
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

/// The app's icon as it stands on a desktop, after Rex's (owner
/// 2026-12-22).
final class IconTile: ChoiceTile {
    let icon: AppIcon

    /// Light clean colour behind the icon, of another tone than its plate, so
    /// the plate stands off it. Each mesh keeps to neighbouring hues: opposite
    /// ones meet in grey and look dirty (owner 2026-12-22).
    // DESIGN-TODO: the mesh's colours are mine; there is no Sketch frame.
    private static let meshes: [AppIcon: NSImage] = Dictionary(uniqueKeysWithValues: AppIcon.allCases.compactMap { icon in
        let hex: [UInt32] = switch icon {
        case .light: [0xDFF9E6, 0xCBF4D8, 0xC0F0DC, 0xCCF5D2, 0xB2ECC8, 0xA8E8D0, 0xD6F7CE, 0xB9EFC4, 0xA0E5C6]
        case .dark: [0xF1EAFF, 0xEADFFF, 0xF8DFFF, 0xE6DEFF, 0xDFD0FF, 0xF2D2FF, 0xE0DCFF, 0xDACCFF, 0xEBCBFF]
        case .yellow: [0xFFF1C9, 0xFFE8B8, 0xFFDEBA, 0xFFECB8, 0xFFE0A6, 0xFFD3AC, 0xFFEFC0, 0xFFDDA8, 0xFFCFAE]
        case .basket: [0xFFECE4, 0xFFE2DA, 0xFFDCE0, 0xFFE4D4, 0xFFD6CC, 0xFFCFD6, 0xFFE8D8, 0xFFDACC, 0xFFD0D0]
        }
        let mesh = MeshGradient(
            width: 3, height: 3,
            points: [[0, 0], [0.55, 0], [1, 0], [0, 0.45], [0.4, 0.6], [1, 0.4], [0, 1], [0.6, 1], [1, 1]],
            colors: hex.map {
                Color(.sRGB, red: Double($0 >> 16 & 255) / 255, green: Double($0 >> 8 & 255) / 255,
                    blue: Double($0 & 255) / 255)
            }
        ).frame(width: size.width - sideInset * 2, height: 56)
        let renderer = ImageRenderer(content: mesh)
        renderer.scale = 2
        return renderer.nsImage.map { (icon, $0) }
    })

    /// Narrower plates, so that all four stand without a scroll (owner
    /// 2026-12-23).
    override class var sideInset: CGFloat { 7 }

    /// The icon lies over the tile, with air above for the hop: out of its
    /// plate it is not cut (owner 2026-12-23).
    private let face: IconFace
    private static let air: CGFloat = 40

    init(_ icon: AppIcon) {
        self.icon = icon
        face = IconFace(image: icon.image)
        super.init(name: icon.title)
        clipsToBounds = false
        face.frame = NSRect(x: 0, y: -Self.air, width: bounds.width, height: bounds.height + Self.air)
        addSubview(face)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isCurrent: Bool { icon == .current }
    override func pick() {
        let isNew = !isCurrent
        UserDefaults.standard.set(icon.rawValue, forKey: AppIcon.key)
        icon.apply()
        guard isNew, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        hopped = CACurrentMediaTime()
        runFrames()
    }

    /// When the icon was picked; it hops from then on. Only a click makes it
    /// hop, not the settings opening (owner 2026-12-23).
    private var hopped: CFTimeInterval?

    override var isMoving: Bool {
        hopped.map { CACurrentMediaTime() - $0 < Self.hops.reduce(0) { $0 + $1.time } } ?? false
    }

    /// Up and down as a thrown thing goes, then once more, lower: the lower
    /// hop is the shorter one, by the same gravity.
    private static let hopHeight: CGFloat = 26
    private static let hops: [(height: CGFloat, time: CFTimeInterval)] = [
        (hopHeight, Motion.Time.hop), (hopHeight * 0.36, Motion.Time.hop * 0.6),
    ]

    /// How high the icon is, `elapsed` seconds after the pick.
    static func lift(after elapsed: CFTimeInterval) -> CGFloat {
        var t = max(0, elapsed)
        for hop in hops {
            if t < hop.time {
                let p = t / hop.time
                return hop.height * 4 * p * (1 - p)
            }
            t -= hop.time
        }
        return 0
    }

    /// Two shadows under the plate, as ⌘P has, only simpler: a soft one that
    /// falls down and a tight one that holds the edge (owner 2026-12-22).
    /// Both take the background's own deep tone: black greys a light colour.
    private func castShadows(of picture: NSRect, plate: CGFloat) {
        // A hair inside the icon's own plate, so only the shadows show.
        let shape = TaskImages.continuous(
            NSRect(x: picture.midX - plate / 2, y: picture.midY - plate / 2, width: plate, height: plate)
                .insetBy(dx: 0.5, dy: 0.5), plate * 0.225
        )
        let tone = switch icon {
        case .light: NSColor(srgbRed: 0.01, green: 0.24, blue: 0.16, alpha: 1)
        case .dark: NSColor(srgbRed: 0.16, green: 0.05, blue: 0.34, alpha: 1)
        case .yellow: NSColor(srgbRed: 0.38, green: 0.15, blue: 0.02, alpha: 1)
        case .basket: NSColor(srgbRed: 0.38, green: 0.07, blue: 0.10, alpha: 1)
        }
        for (opacity, blur, drop) in [(0.36, 8, 3.5), (0.26, 2, 1)] as [(CGFloat, CGFloat, CGFloat)] {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = tone.withAlphaComponent(opacity)
            shadow.shadowBlurRadius = blur
            shadow.shadowOffset = NSSize(width: 0, height: -drop)
            shadow.set()
            NSColor.black.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    override func drawPicture(in picture: NSRect, fill: CGFloat, tick: CGFloat) {
        Self.meshes[icon]?.draw(
            in: picture, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        )
        // The icon's own plate is 40 pt: the image has its shadow's air round
        // it. Picked, it hops as in the Dock when its app opens.
        let side: CGFloat = 50
        let lift = hopped.map { Self.lift(after: CACurrentMediaTime() - $0) } ?? 0
        let place = picture.offsetBy(dx: 0, dy: -lift)
        // The shadow lies on the plate: it thins out as the icon leaves it.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(1 - lift / Self.hopHeight)
        castShadows(of: place, plate: side * 0.8)
        NSGraphicsContext.restoreGraphicsState()
        face.place = NSRect(
            x: place.midX - side / 2, y: place.midY - side / 2 + Self.air, width: side, height: side
        )
    }
}

/// The icon alone, over its tile; the clicks go to the tile.
// CUSTOM-VIEW: an NSImageView has no air for the image to hop into.
private final class IconFace: NSView {
    private let image: NSImage
    var place = NSRect.zero {
        didSet { if place != oldValue { needsDisplay = true } }
    }

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(
            in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )
    }
}

/// The choices that all fit: they stand in the middle of their card and
/// nothing cuts what leaves its plate.
final class TileRow: NSView {
    private let tiles: [ChoiceTile]

    init(tiles: [ChoiceTile]) {
        self.tiles = tiles
        super.init(frame: .zero)
        clipsToBounds = false
        tiles.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = ChoiceTile.size.width
        let lead = ((bounds.width - CGFloat(tiles.count) * width) / 2).rounded()
        for (index, tile) in tiles.enumerated() {
            tile.frame.origin = NSPoint(x: lead + CGFloat(index) * width, y: 0)
        }
    }
}

/// The row of choices: it scrolls sideways in its card, as Rex's app icons
/// do, fading where there is more.
final class TileStrip: NSScrollView {
    private let fade = CAGradientLayer()

    init(tiles: [ChoiceTile]) {
        super.init(frame: .zero)
        let row = NSView(frame: NSRect(
            x: 0, y: 0,
            width: CGFloat(tiles.count) * ChoiceTile.size.width + 16, height: ChoiceTile.size.height
        ))
        for (index, tile) in tiles.enumerated() {
            tile.frame.origin = NSPoint(x: 8 + CGFloat(index) * ChoiceTile.size.width, y: 0)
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

/// A strip of choices, one picked at a time.
private struct TilePictures: NSViewRepresentable {
    /// Only here so the tiles repaint when it changes.
    let accent: AccentChoice
    let tiles: () -> [ChoiceTile]
    /// Off for the few that fit.
    var scrolls = true
    var choose: () -> Void = {}

    @MainActor
    final class Coordinator: NSObject {
        var tiles: [ChoiceTile] = []
        var choose: () -> Void = {}

        @objc func pick(_ sender: ChoiceTile) {
            sender.pick()
            mark()
            choose()
        }

        func mark() {
            for tile in tiles { tile.chosen = tile.isCurrent }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        coordinator.choose = choose
        coordinator.tiles = tiles()
        for tile in coordinator.tiles {
            tile.target = coordinator
            tile.action = #selector(Coordinator.pick(_:))
        }
        coordinator.mark()
        guard scrolls else { return TileRow(tiles: coordinator.tiles) }
        let strip = TileStrip(tiles: coordinator.tiles)
        // The one in use is in sight.
        DispatchQueue.main.async {
            if let tile = coordinator.tiles.first(where: \.chosen) {
                tile.scrollToVisible(tile.bounds.insetBy(dx: -28, dy: 0))
            }
        }
        return strip
    }

    func updateNSView(_ view: NSView, context: Context) {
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
    @Published var language = AppLanguage.current
    @Published var accent = AccentChoice.current
    @Published var page = Page.general
    @Published var spaceAccent = SpaceAccent.isOn
    /// The accent in force, mirrored from `BoardStore.accentColor` (owner
    /// 2026-12-16): the whole page reads one value.
    @Published var accentColor = Palette.accent
    /// The open space's own color, mirrored from `BoardStore` (owner
    /// 2026-12-16): turning the switch on presses straight into it.
    var spaceColor = Palette.accent
    var onSpaceAccent: () -> Void = {}
    var columns: [(id: String, title: String)] = []
    var onTimer: () -> Void = {}
    var onColumn: (String) -> Void = { _ in }
    var onAutoMove: (Bool) -> Void = { _ in }
    var onCheckUpdates: () -> Void = {}
    var onReleaseHistory: () -> Void = {}

    enum Page: String, CaseIterable {
        case general, look, pomodoro, links

        var title: String {
            switch self {
            case .general: L10n.Settings.pageGeneral
            case .pomodoro: L10n.Settings.pagePomodoro
            case .look: L10n.Settings.pageLook
            case .links: L10n.Settings.pageLinks
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .pomodoro: "timer"
            case .look: "checklist"
            case .links: "link"
            }
        }

        var tint: Color {
            switch self {
            case .general: .gray
            case .pomodoro: .red
            case .look: .blue
            case .links: .green
            }
        }
    }
}


private extension Spring {
    /// The same spring, for a SwiftUI keyframe.
    var keyframe: SwiftUI.Spring { SwiftUI.Spring(mass: mass, stiffness: stiffness, damping: damping) }
}

struct PageIcon: View {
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
                SpringKeyframe(1.22, duration: Motion.Time.swellUp, spring: Motion.slower.bouncy1.keyframe)
                SpringKeyframe(1.0, duration: Motion.Time.swellDown, spring: Motion.slower.bouncy2.keyframe)
            }
    }

    /// SF Symbols' own bounce.
    private var symbol: some View {
        Image(systemName: page.symbol).symbolEffect(.bounce, value: picked)
    }
}

/// The settings' rows and cards (owner 2026-12-13: one to one), under
/// square tabs, an icon over its name. The numbers come from the owner's
/// reference pictures; the name keeps the source out of the code.
enum Metrics {
    static let row: CGFloat = 42
    /// Between islands: 24 in the frame is ~27 to the glyphs, as on the
    /// owner's reference picture (2026-12-18).
    static let gap: CGFloat = 24
    /// A row is 12 in from the card, its labels 4 more (owner 2026-12-13).
    static let inset: CGFloat = 12
    static let labelInset: CGFloat = 2
    /// Measured off the owner's reference picture, as the row and insets
    /// are.
    static let radius: CGFloat = 16
    /// The island's border, its row lines and the select cards' edge, after
    /// the owner's reference (2026-12-23): fainter than the separator colour.
    static var lineInk: NSColor { NSColor.labelColor.withAlphaComponent(0.08) }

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
    /// The square tabs' corner, the hover fill's and the pill's alike.
    static let tabRadius: CGFloat = 12
    /// The page's plate inside a tab.
    static let iconSide: CGFloat = 20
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
        VStack(alignment: .leading, spacing: Metrics.gap) {
            Titled(L10n.Settings.sectionBlocker) {
                Card {
                    row(L10n.Settings.blockerBlock) {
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
                            row(L10n.Settings.blockerAccess) {
                                Button(L10n.Settings.blockerOpenSettings, action: ask).buttonStyle(Plate())
                            }
                        }
                    }
                    Group {
                        Card {
                            ForEach(blocker.rules.sites, id: \.self) { name in
                                row(name) { remove { $0.sites.removeAll { $0 == name } } }
                            }
                            row(L10n.Settings.blockerSite) {
                                TextField(L10n.Settings.blockerSitePlaceholder, text: $site)
                                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                                    .onSubmit(addSite)
                            }
                        }
                        Card {
                            ForEach(blocker.rules.apps, id: \.self) { id in
                                row(Self.name(id)) { remove { $0.apps.removeAll { $0 == id } } }
                            }
                            row(L10n.Settings.blockerApp) { Button(L10n.Settings.blockerAddApp, action: addApp).buttonStyle(Plate()) }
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
            Text(L10n.Settings.blockerRunning)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func change(_ edit: @escaping (inout BlockRules) -> Void) {
        withAnimation(Self.grow) { blocker.change(edit) }
    }

    private func ask() { AccessibilityEnforcer.open() }

    private func row(_ title: String, @ViewBuilder _ tail: () -> some View) -> some View {
        HStack {
            Text(title).lineLimit(1).padding(.horizontal, Metrics.labelInset)
            Spacer(minLength: 8)
            tail()
        }
        .padding(.horizontal, Metrics.inset)
        .frame(minHeight: Metrics.row)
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
    fileprivate func island(clips: Bool = true) -> some View { modifier(Island(clips: clips)) }
}

/// The line between two rows of an island: the island border's ink and
/// point, from border to border without lying over either.
struct SettingsRule: View {
    var body: some View {
        Rectangle().fill(Color(nsColor: Metrics.lineInk))
            .frame(height: Layout.divider)
            .padding(.horizontal, Layout.divider)
    }
}

private struct Island: ViewModifier {
    let clips: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        let ground = content.background(Metrics.card, in: shape)
        Group {
            // Rows coming and going stay within the island.
            if clips { ground.clipShape(shape) } else { ground }
        }
        // The line lies on the fill, as the rows' do: outside it, over
        // the window's glass, the same ink read as another colour.
        .overlay(shape.strokeBorder(Color(nsColor: Metrics.lineInk), lineWidth: Layout.divider))
    }
}

/// The button in a row, as Metrics's «Check Now».
private struct Plate: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // 24 pt tall, 9 above, below and beside the row (owner): its text
        // 10 in from the button's ends, the button 9 off the island's edge.
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.primary.opacity(configuration.isPressed ? 0.13 : 0.07), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.07)))
            .contentShape(shape)
            .padding(.trailing, 9 - Metrics.inset)
    }
}

private struct Card<Content: View>: View {
    var clips = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        SettingsRule()
                    }
                    row
                }
            }
        }
        .island(clips: clips)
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
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, Metrics.inset + Metrics.labelInset)
            VStack(alignment: .leading, spacing: Metrics.gap) { content }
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
            Text(title).padding(.horizontal, Metrics.labelInset)
            Spacer(minLength: 8)
            control
        }
        .font(.system(size: 13))
        .padding(.horizontal, Metrics.inset)
        .frame(height: Metrics.row)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    /// The page's top air and the rule's hard edge — both set by the window,
    /// from where the system put the traffic lights: four equal airs (owner
    /// 2026-12-18).
    let header: CGFloat
    let cut: CGFloat
    /// Air under the last card at the end of the scroll.
    private static let tail: CGFloat = 96
    static let side: CGFloat = 24

    init(model: SettingsModel, header: CGFloat, cut: CGFloat) {
        self.model = model
        self.header = header
        self.cut = cut
    }

    /// A page, once visited, stays alive with its own scroll: every page
    /// keeps its own position (owner 2026-12-18). The never-visited ones
    /// do not stand at all.
    @State private var visits: Set<SettingsModel.Page> = []

    var body: some View {
        ZStack {
            plane(.general) { general }
            plane(.pomodoro) { pomodoro }
            plane(.look) { look }
            plane(.links) { links }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // One accent for the whole project (owner 2026-12-16): the value
        // the store keeps beside the spaces — the space's colour while
        // «Акцент цветом спейса» is on, the chosen one otherwise. Every
        // switch on every page reads it.
        .tint(Color(nsColor: model.accentColor))
        .ignoresSafeArea()
        .onAppear { visits.insert(model.page) }
        .onChange(of: model.page) { _, now in visits.insert(now) }
    }

    /// One page's own scroll and soft edges. The open one shows; the rest
    /// stand unseen and give nothing to the hand.
    @ViewBuilder
    private func plane(
        _ page: SettingsModel.Page, @ViewBuilder content: () -> some View
    ) -> some View {
        if visits.contains(page) {
            ScrollView {
                // The page's sections share one rhythm: the sections' own
                // Groups would otherwise fall on the implicit ~8 pt.
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    content()
                }
                    // Islands grow and give way, never jump.
                    .animation(.smooth(duration: Motion.Time.normal), value: agents)
                    .animation(.smooth(duration: Motion.Time.normal), value: model.spaceAccent)
                    .padding(.horizontal, Self.side)
                    .padding(.top, header)
                    .padding(.bottom, Self.tail)
            }
            .scrollIndicators(.never)
            .opacity(model.page == page ? 1 : 0)
            .allowsHitTesting(model.page == page)
            .accessibilityHidden(model.page != page)
            // A hard edge at the rule under the tab bar — the pages do not
            // melt under the tabs (owner 2026-12-18); the foot is everyone's.
            .footMelt()
            .mask {
                VStack(spacing: 0) {
                    Color.clear.frame(height: cut)
                    Color.black
                }
            }
        }
    }

    private func menu<T: Hashable>(
        _ title: String, _ value: Binding<T>, _ options: [T], name: @escaping (T) -> String
    ) -> some View {
        Row(title) {
            // Metrics's pop-up: the value, then a small round chevron.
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
                        .padding(.horizontal, Metrics.labelInset)
                    PopUpKnob()
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(model.locked && model.page == .pomodoro && ![L10n.Settings.workColumn, L10n.Settings.melody].contains(title) || title == L10n.Settings.melody && !model.sound ? 0.4 : 1)
        }
    }

    private func minutes(_ title: String, _ value: Binding<UInt32>, _ usual: [UInt32]) -> some View {
        menu(title, value, Set(usual).union([value.wrappedValue]).sorted()) { L10n.Settings.minutesValue($0) }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>, tint: Color? = nil) -> some View {
        Row(title) {
            if let tint {
                Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .tint(tint)
            } else {
                // One handle for every switch (owner 2026-12-16): the
                // effective accent, explicitly, never the system one.
                Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .tint(Color(nsColor: model.accentColor))
            }
        }
    }

    private func bound<T>(_ path: ReferenceWritableKeyPath<SettingsModel, T>) -> Binding<T> {
        Binding(get: { model[keyPath: path] }, set: { model[keyPath: path] = $0; model.onTimer() })
    }

    @AppStorage(FocusMode.key) private var focusOn = false
    @AppStorage(Telemetry.key) private var telemetry = true
    @AppStorage(FocusMode.autoKey) private var focusAuto = false
    @AppStorage(SwipeScrollView.key) private var swipeSpaces = true
    @State private var agents = UserDefaults.standard.bool(forKey: AgentSocket.key)
    @State private var copied = ""

    private func copy(_ text: String, shown: String = "") -> some View {
        Button {
            Clipboard.board.clearContents()
            Clipboard.board.setString(text, forType: .string)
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
            Titled(L10n.Settings.sectionAppearance) {
                Card {
                    menu(L10n.Settings.theme, Binding(get: { model.theme }, set: {
                        model.theme = $0
                        UserDefaults.standard.set($0.rawValue, forKey: AppTheme.key)
                        $0.apply()
                    }), AppTheme.allCases) { $0.title }
                    toggle(L10n.Settings.spaceAccent, Binding(get: { model.spaceAccent }, set: {
                        model.spaceAccent = $0
                        SpaceAccent.isOn = $0
                        model.onSpaceAccent()
                        // While off the switch presses straight into the space's
                        // colour; while on it rests in it (owner 2026-12-16).
                    }), tint: Color(nsColor: model.spaceAccent
                        ? model.accentColor : model.spaceColor))
                    if !model.spaceAccent {
                        // The choice only hides: the saved accent comes back
                        // with the toggle (owner 2026-12-16).
                        Row(L10n.Settings.accent) { swatches }
                    }
                }
            }
            Titled(L10n.Settings.icon) {
                // The picked icon hops out over the island's edge.
                Card(clips: false) {
                    TilePictures(accent: model.accent, tiles: { AppIcon.allCases.map(IconTile.init) }, scrolls: false)
                        .frame(height: ChoiceTile.size.height)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                }
            }
            Titled(L10n.Settings.sectionApp) {
                Card {
                    Row(L10n.Settings.version) {
                        VersionBadge()
                    }
                    // The words sit in built menus and labels, so the choice
                    // shows from the next launch (owner 2026-12-18).
                    menu(L10n.Settings.language, Binding(get: { model.language }, set: {
                        model.language = $0
                        UserDefaults.standard.set($0.rawValue, forKey: AppLanguage.key)
                    }), AppLanguage.allCases) { "\($0.flag) \($0.title)" }
                    toggle(L10n.Telemetry.setting, Binding(get: { telemetry }, set: {
                        telemetry = $0
                        Telemetry.enabled = $0
                    }))
                    Row(L10n.Settings.updates) {
                        Button(L10n.Settings.check) { model.onCheckUpdates() }
                            .buttonStyle(Plate())
                    }
                    Row(L10n.Settings.whatsNew) {
                        Button(L10n.Settings.show) { model.onReleaseHistory() }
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
            Titled(L10n.Settings.sectionDurations) {
                Card {
                    minutes(L10n.Settings.work, bound(\.work), [15, 20, 25, 30, 40, 45, 50, 60, 90])
                    minutes(L10n.Settings.shortBreak, bound(\.shortBreak), [3, 5, 10, 15])
                    minutes(L10n.Settings.longBreak, bound(\.longBreak), [10, 15, 20, 30])
                    menu(L10n.Settings.longBreakEvery, bound(\.every), Array(2...8)) { L10n.Settings.everyValue(Int($0)) }
                }
            }
            Titled(L10n.Settings.sectionPhases) {
                Card {
                    toggle(L10n.Settings.autoBreak, bound(\.autoBreak))
                    toggle(L10n.Settings.autoWork, bound(\.autoWork))
                }
            }
        }
        .disabled(model.locked)
        // Not the timer's own: may be changed while it runs.
        Titled(L10n.Settings.sectionSound) {
            Card {
                toggle(L10n.Settings.soundEnd, Binding(get: { model.sound }, set: {
                    model.sound = $0
                    UserDefaults.standard.set($0, forKey: PomodoroNotifications.soundKey)
                }))
                menu(L10n.Settings.melody, Binding(get: { model.soundName }, set: {
                    model.soundName = $0
                    UserDefaults.standard.set($0, forKey: PomodoroNotifications.soundNameKey)
                    // Heard as it is picked.
                    NSSound(named: $0)?.play()
                }), PomodoroNotifications.sounds) { $0 }
                .disabled(!model.sound)
            }
        }
        Titled(L10n.Settings.sectionFocus) {
            Card {
                toggle(L10n.Settings.focusWindow, Binding(get: { focusOn }, set: {
                            focusOn = $0
                            NotificationCenter.default.post(name: FocusMode.changed, object: nil)
                        }))
                toggle(L10n.Settings.focusOnPomodoro, $focusAuto)
            }
        }
        Titled(L10n.Settings.sectionTracking) {
            Card {
                menu(
                    L10n.Settings.workColumn,
                    Binding(get: { model.column }, set: { model.column = $0; model.onColumn($0) }),
                    model.columns.map(\.id)
                ) { id in model.columns.first { $0.id == id }?.title ?? "—" }
            }
        }
        if model.locked {
            Text(L10n.Settings.pomodoroRunning)
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, Metrics.inset + Metrics.labelInset).padding(.top, -8)
        }
    }

    @ViewBuilder private var look: some View {
        Titled(L10n.Settings.sectionTasks) {
            Card {
                toggle(L10n.Settings.autoMoveDone, Binding(
                    get: { model.autoMoveDone }, set: { model.autoMoveDone = $0; model.onAutoMove($0) }
                ))
            }
        }
        // DESIGN-TODO: no such list in Sketch; the page's own rows.
        Titled(L10n.Settings.sectionProps) {
            PropsSettings(row: Metrics.row, tint: Color(nsColor: model.accentColor)).island()
        }
        Titled(L10n.Settings.sectionNested) {
            Card {
                TilePictures(accent: model.accent, tiles: { TreeStyle.allCases.map(TreeTile.init) }) {
                    // The boards on screen take it at once.
                    func redraw(_ view: NSView) {
                        view.needsDisplay = true
                        view.subviews.forEach(redraw)
                    }
                    NSApp.windows.compactMap(\.contentView).forEach(redraw)
                }
                .frame(height: ChoiceTile.size.height)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
        Titled(L10n.Settings.sectionSpaces) {
            SwipeDemo(on: swipeSpaces)
                .frame(height: 120)
                .island()
                .opacity(swipeSpaces ? 1 : 0.4)
            Card {
                toggle(L10n.Settings.swipeSpaces, $swipeSpaces)
            }
        }
    }

    /// What talks to other programs.
    @ViewBuilder private var links: some View {
        Titled(L10n.Settings.sectionAgents) {
            Card {
                toggle(L10n.Settings.agentsAccess, Binding(get: { agents }, set: {
                    let on = $0
                    agents = on
                    UserDefaults.standard.set(on, forKey: AgentSocket.key)
                    copied = ""
                    NotificationCenter.default.post(name: AgentSocket.changed, object: nil)
                }))
                if agents {
                    Row(L10n.Settings.serverAddress) { copy(AgentHTTP.address, shown: AgentHTTP.address) }
                    Row(L10n.Settings.claudeCommand) {
                        copy("claude mcp add --transport http Cherry \(AgentHTTP.address)")
                    }
                }
            }
        }
    }

    private var swatches: some View {
        HStack(spacing: 7) {
            ForEach(AccentChoice.allCases, id: \.self) { choice in
                Button {
                    model.accent = choice
                    UserDefaults.standard.set(choice.rawValue, forKey: AccentChoice.key)
                    model.accentColor = Palette.accent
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

/// The hard line under the tab row: the pages end there, they do not melt
/// under the tabs (owner 2026-12-18). The board's header rule, at its
/// colour.
// CUSTOM-VIEW: a separator line — AppKit has no rule control.
private final class Rule: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Palette.divider.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The tab row beside the pages, no longer inside them: the push carries
/// only the page canvas (owner 2026-12-18). Watching the model itself, so
/// the pill rides its spring whenever the page changes, from wherever.
private struct TabRow: View {
    @ObservedObject var model: SettingsModel
    /// The pick goes through the window: the old page's picture is taken
    /// while it is still the one on screen (owner 2026-12-18).
    var onPick: (SettingsModel.Page) -> Void

    var body: some View {
        PageTabs(page: Binding(
            get: { model.page },
            set: { onPick($0) }
        ))
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.tab.height + 2 * TabScroller.spill)
        // The window lays the row itself, from the traffic lights (owner
        // 2026-12-18): the titlebar's safe air does not push it down.
        .ignoresSafeArea()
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

    private let host: NSHostingController<AnyView>
    private var releaseHistory: ReleaseHistoryController?
    private var openings = 0
    /// The chrome's views, laid by `layoutChrome` on every first opening.
    private var chromeTabs: NSView?
    private var chromeRule: NSView?
    /// The four equal airs' edges for the page: the rule's line and the
    /// page's top (owner 2026-12-18).
    private var lineTop: CGFloat = 0
    private var pageTop: CGFloat = 0
    /// The step under the lights (owner 2026-12-18).
    private static let step: CGFloat = 12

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
        host = NSHostingController(rootView: AnyView(EmptyView()))
        // One size for every page.
        host.sizingOptions = []
        // The glass is the window's own view, the pages lie over it: put
        // behind them from SwiftUI it stayed a flat grey. Beside them, not
        // round them: inside it the controls turn vibrant, and under the
        // page's soft-edge mask the off switch loses its track. The tab row
        // stands its own host above the pages: the push carries only the
        // page canvas (owner 2026-12-18), as the board's tabs stand while
        // the columns travel.
        let ground = NSView()
        let glass = NSVisualEffectView()
        glass.material = .menu
        glass.blendingMode = .behindWindow
        glass.state = .active
        let tabs = NSHostingView(rootView: TabRow(model: model, onPick: { [weak self] page in
            self?.pick(page)
        }))
        // A hard line under the tab row: the pages end there, they do not
        // melt under the tabs (owner 2026-12-18). The board's header rule,
        // at its colour.
        // CUSTOM-VIEW: a separator line — AppKit has no rule control.
        let rule = Rule()
        rule.autoresizingMask = [.width, .minYMargin]
        tabs.autoresizingMask = [.width, .minYMargin]
        for view in [glass, host.view] {
            view.frame = ground.bounds
            view.autoresizingMask = [.width, .height]
            ground.addSubview(view)
        }
        ground.addSubview(rule)
        ground.addSubview(tabs)
        let frame = NSViewController()
        frame.view = ground
        frame.addChild(host)
        window.contentViewController = frame
        window.setContentSize(NSSize(width: 420, height: 580))
        chromeTabs = tabs
        chromeRule = rule
        window.title = L10n.Settings.windowTitle
        // Where it stood, it stands again (owner 2026-12-15).
        window.setFrameAutosaveName("Settings")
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
        model.onReleaseHistory = { [weak self] in self?.showReleaseHistory() }
    }

    /// The page leaving, as the board's space leaves: a picture that rides
    /// the push's own spring out (owner 2026-12-18).
    private var departing: NSImage?

    /// The page's picture, soft edges and all, while it is still the one on
    /// screen. Reduce Motion lets the pages swap without a push, as the
    /// board's slide does.
    private func snapshotPage() -> NSImage? {
        let view = host.view
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// The whole canvas travels over, the old page leaving as the new comes:
    /// the board's own spring, one width, whatever lies between.
    private func slide(_ leaving: NSImage, forward: Bool) {
        let view = host.view
        let width = view.bounds.width
        let way = forward ? width : -width
        let old = NSImageView(frame: NSRect(x: -way, y: 0, width: width, height: view.bounds.height))
        old.image = leaving
        old.imageScaling = .scaleNone
        view.addSubview(old)
        view.wantsLayer = true
        let law = Motion.normal.eased
        let travel = CASpringAnimation(keyPath: "transform.translation.x")
        travel.fromValue = way
        travel.toValue = 0
        travel.mass = law.mass
        travel.stiffness = law.stiffness
        travel.damping = law.damping
        travel.duration = travel.settlingDuration
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.removeFromSuperview() }
        view.layer?.add(travel, forKey: "page")
        CATransaction.commit()
    }

    /// The push: the picture goes first — while the old page is still the
    /// one committed on screen — then the page changes, and the spring
    /// carries one over the other (owner 2026-12-18).
    private func pick(_ page: SettingsModel.Page) {
        guard page != model.page else { return }
        let forward = (SettingsModel.Page.allCases.firstIndex(of: page) ?? 0)
            > (SettingsModel.Page.allCases.firstIndex(of: model.page) ?? 0)
        let leaving = snapshotPage()
        model.page = page
        guard let leaving else { return }
        slide(leaving, forward: forward)
    }

    /// The release history over the settings window: a layer, not a panel —
    /// the pages blur under it (owner 2026-12-15).
    func showReleaseHistory() {
        guard releaseHistory?.isShown != true else { return }
        let controller = ReleaseHistoryController()
        releaseHistory = controller
        controller.present(over: window)
    }

    /// The accents the window shows, from the store's one value (owner
    /// 2026-12-16): the effective one and the space's own colour.
    func syncAccents(store: BoardStore) {
        model.accentColor = store.accentColor
        model.spaceColor = store.currentSpaceColor
    }

    /// The chrome's geometry from the traffic lights (owner 2026-12-18):
    /// four equal airs — to the lights, to the tabs, to the rule, to the
    /// page. The lights sit where the system put them; they are laid out by
    /// the time the window first opens.
    private func layoutChrome() {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let ground = window.contentView,
              let button = window.standardWindowButton(.closeButton),
              let superview = button.superview else { return }
        let lights = superview.convert(button.frame, to: ground)
        guard lights.maxY > 0 else { return }
        let height = ground.bounds.height
        // The lights sit where the system put them (19 pt here); below them
        // everything follows a 12 pt step — to the tabs, to the rule, to
        // the page (owner 2026-12-18).
        let pillTop = height - lights.minY + Self.step
        lineTop = pillTop + Metrics.tab.height + Self.step
        pageTop = lineTop + Self.step
        let row = Metrics.tab.height + 2 * TabScroller.spill
        chromeTabs?.frame = NSRect(
            x: 0, y: height - (pillTop - TabScroller.spill) - row,
            width: ground.bounds.width, height: row
        )
        chromeRule?.frame = NSRect(
            x: 0, y: Hairline.snap(height - lineTop, in: ground) - Hairline.width(in: ground),
            width: ground.bounds.width, height: Hairline.width(in: ground)
        )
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
        model.accentColor = Palette.accent
        model.soundName = PomodoroNotifications.soundName
        model.spaceAccent = SpaceAccent.isOn
        model.columns = ColumnId.all.map { ($0.value, $0.presentation.title) }
        model.column = workingColumn.value
        // A cycle under way is not to be set up.
        model.locked = locked
        // Controls made before the values came would travel to them in sight:
        // each opening makes them anew.
        if !window.isVisible {
            openings += 1
            layoutChrome()
            host.rootView = AnyView(SettingsView(model: model, header: pageTop, cut: lineTop)
                .frame(width: 420, height: 580).id(openings))
            host.view.layoutSubtreeIfNeeded()
        }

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

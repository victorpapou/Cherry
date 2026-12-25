import AppKit
import CherryUI

/// How the head over the rows looks: the board's and the archive's alike
/// (owner 2026-12-23).
struct HeadRecipe: Codable, Equatable {
    var on = true
    /// The system's thin film, by the layers of its own bar on macOS 27.3:
    /// the rows barely blurred, over them a much blurred copy, then the page's
    /// colour. Off, the one blurred material of before (owner 2026-12-23).
    var film = true
    var near = 2.2
    var far = 16.0
    var farOpacity = 0.6
    /// The page's colour over the film: with it words under the head keep
    /// about as little contrast as under the system's bar (measured).
    var filmShare = 0.8
    var material = NSVisualEffectView.Material.headerView.rawValue
    var within = true
    /// The blur's radius, pt; the system's own is 30. At 3 it was too weak,
    /// at 6 and 8 too strong (owner 2026-12-23).
    var blur = 5.0
    /// Of the material over the sharp rows.
    var opacity = 0.8
    /// A colour over it, sRGB, and how much of it. `nil` is the page's own:
    /// it keeps the head from going grey in the dark.
    var color: [Double]?
    var share = 0.5

    static let standard = HeadRecipe()

    var tint: NSColor {
        guard let color, color.count == 3 else { return Palette.contentBG }
        return NSColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1)
    }
}

/// The head over the columns' rows and over the archive's cards: the system's
/// material with a colour on it. The system's own scroll edge draws under one
/// scroll view of a row, never under all (macOS 27.3), so both have this.
final class HeadVeil: NSView {
    private let glass = HeadGlass()
    private let haze = HeadGlass()
    private let ground = HeadGround()
    private let rule: Hairline?

    override var isFlipped: Bool { true }

    /// The board's own line lies over all its columns; the archive's comes
    /// and goes with its head.
    init(line: Bool = false) {
        rule = line ? Hairline() : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        for view in [glass, haze, ground] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        if let rule { addSubview(rule) }
        NotificationCenter.default.addObserver(self, selector: #selector(dress), name: HeadTuning.changed, object: nil)
        dress()
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func dress() {
        let recipe = HeadTuning.recipe(dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        // Asked for no transparency, nothing sharp may show through.
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        glass.wear(recipe, look: recipe.film
            ? .init(blur: recipe.near, opacity: 1, scale: 0.5, bare: true)
            : .init(blur: recipe.blur, opacity: solid ? 1 : recipe.opacity, scale: recipe.blur < 16 ? 1 : 0.125))
        haze.isHidden = !recipe.film
        if recipe.film {
            haze.wear(recipe, look: .init(blur: recipe.far, opacity: solid ? 1 : recipe.farOpacity, scale: 0.25, bare: true))
        }
        ground.fill = (recipe.tint, recipe.film ? (solid ? 1 : recipe.filmShare) : recipe.share)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        dress()
    }

    override func layout() {
        super.layout()
        let line = Hairline.width(in: self)
        rule?.frame = NSRect(x: 0, y: bounds.height - line, width: bounds.width, height: line)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
}

/// The colour over the material.
private final class HeadGround: NSView {
    /// The share is laid on only when drawn: `withAlphaComponent` fixes a
    /// system colour in the theme of the moment.
    var fill: (color: NSColor, share: CGFloat) = (.clear, 0) { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.color.withAlphaComponent(fill.share).cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The system's material with a blur of a chosen strength, under a colour.
final class HeadGlass: NSVisualEffectView {
    struct Look {
        var blur: CGFloat
        var opacity: CGFloat
        /// How fine a picture is taken: the material's own eighth is too
        /// coarse for a weak blur.
        var scale: CGFloat
        /// Only the blurred copy, with none of the material's own colour.
        var bare = false
    }
    private var look = Look(blur: 30, opacity: 1, scale: 0.125)

    init() {
        super.init(frame: .zero)
        // The panel takes the keys now and then: the look must not follow.
        state = .active
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Clicks and the cursor stay the head's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func wear(_ recipe: HeadRecipe, look: Look) {
        material = NSVisualEffectView.Material(rawValue: recipe.material) ?? .headerView
        blendingMode = recipe.within ? .withinWindow : .behindWindow
        self.look = look
        alphaValue = look.opacity
        needsLayout = true
        soften()
        // A new material's layers come with the next pass.
        DispatchQueue.main.async { [weak self] in self?.soften() }
    }

    override func updateLayer() {
        super.updateLayer()
        soften()
    }

    override func layout() {
        super.layout()
        soften()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.soften() }
    }

    /// The blur's strength is not in the public API: without the layer or its
    /// filter the material stays as the system draws it.
    private func soften() {
        guard let layer, let backdrop = Self.backdrop(in: layer) else { return }
        // The material's own colour lies beside the copy.
        for part in backdrop.superlayer?.sublayers ?? [] where part !== backdrop && part.isHidden != look.bare {
            part.isHidden = look.bare
        }
        let old = (backdrop.filters ?? []).compactMap { $0 as? NSObject }
        func kind(_ filter: NSObject) -> String? { filter.value(forKey: "type") as? String }
        guard let now = old.first(where: { kind($0) == "gaussianBlur" })?.value(forKey: "inputRadius") as? CGFloat
        else { return }
        let tinted = old.contains { kind($0) == "colorMatrix" }
        guard abs(now - look.blur) > 0.01 || tinted != look.bare else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var filters: [NSObject] = old.filter { kind($0) != "colorMatrix" }.map { filter in
            guard kind(filter) == "gaussianBlur", let copy = filter.copy() as? NSObject else { return filter }
            copy.setValue(look.blur, forKey: "inputRadius")
            return copy
        }
        if look.bare, let matrix = Self.filmColours() { filters.insert(matrix, at: min(1, filters.count)) }
        backdrop.filters = filters
        backdrop.setValue(look.scale, forKey: "scale")
        CATransaction.commit()
    }

    /// The colours of the system's film: a little richer. Its own also adds
    /// 0.03 of light, and an empty head then stood out from a dark page
    /// (owner 2026-12-23).
    private static func filmColours() -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "colorMatrix")?.takeUnretainedValue() as? NSObject
        else { return nil }
        let matrix: [Float] = [
            1.197, -0.179, -0.018, 0, 0,
            -0.053, 1.071, -0.018, 0, 0,
            -0.053, -0.179, 1.232, 0, 0,
            0, 0, 0, 1, 0,
        ]
        let value = matrix.withUnsafeBytes { NSValue(bytes: $0.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}") }
        filter.setValue(value, forKey: "inputColorMatrix")
        return filter
    }

    private static func backdrop(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer" { return layer }
        return layer.sublayers?.lazy.compactMap(backdrop(in:)).first
    }
}

import AppKit
import YattUI

/// How the head over the rows looks: the board's and the archive's alike
/// (owner 2026-12-23).
struct HeadRecipe: Codable, Equatable {
    var on = true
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
        for view in [glass, ground] {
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
        glass.wear(recipe)
        ground.fill = (recipe.tint, recipe.share)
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
    private var blur: CGFloat = 30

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

    func wear(_ recipe: HeadRecipe) {
        material = NSVisualEffectView.Material(rawValue: recipe.material) ?? .headerView
        blendingMode = recipe.within ? .withinWindow : .behindWindow
        blur = recipe.blur
        // Asked for no transparency, the material is opaque: nothing sharp
        // may show through it then either.
        alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : recipe.opacity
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
        let old = (backdrop.filters ?? []).compactMap { $0 as? NSObject }
        func isBlur(_ filter: NSObject) -> Bool { filter.value(forKey: "type") as? String == "gaussianBlur" }
        guard let now = old.first(where: isBlur)?.value(forKey: "inputRadius") as? CGFloat, abs(now - blur) > 0.01
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.filters = old.map { filter in
            guard isBlur(filter), let copy = filter.copy() as? NSObject else { return filter }
            copy.setValue(blur, forKey: "inputRadius")
            return copy
        }
        // The system takes the picture at an eighth: a weak blur over that
        // would be nothing but the eighth.
        backdrop.setValue(blur < 16 ? 1 : 0.125, forKey: "scale")
        CATransaction.commit()
    }

    private static func backdrop(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer" { return layer }
        return layer.sublayers?.lazy.compactMap(backdrop(in:)).first
    }
}

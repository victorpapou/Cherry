import AppKit

/// AppKit-native Liquid Glass capsule with drawn glyphs.
///
/// Phase-1 counterpart of the SwiftUI `GlassCapsule`: same material rules —
/// `NSGlassEffectView` regular style, radius = height/2, reduced shadow radius,
/// interactive — with an `NSVisualEffectView` fallback. The content container
/// is a plain `NSView` (not flipped) so SF Symbols are not mirrored.
public final class GlassButton: NSView {
    public enum GlyphContent {
        case symbol(String)
        case text(String)
        /// A bitmap (e.g. the account avatar) inside the capsule.
        case image(NSImage)
    }

    /// One glyph inside the capsule. `frame` is top-left based, local to the
    /// capsule, exactly as the Sketch frames read. `weight` applies to
    /// `.symbol` content only (owner 2026-12-12: chevron — semibold).
    /// `compositing` names a Core Animation compositing filter (e.g.
    /// `multiplyBlendMode`, the traffic lights' dark glyphs); nil draws as is.
    /// `frameIsExact` pins a symbol to its frame as is (by default a symbol
    /// is centred by its own fitting size).
    public struct Glyph {
        public var content: GlyphContent
        public var size: CGFloat
        public var color: NSColor
        public var frame: CGRect
        public var weight: NSFont.Weight
        public var compositing: String?
        public var frameIsExact: Bool

        public init(
            content: GlyphContent,
            size: CGFloat,
            color: NSColor,
            frame: CGRect,
            weight: NSFont.Weight = .regular,
            compositing: String? = nil,
            frameIsExact: Bool = false
        ) {
            self.content = content
            self.size = size
            self.color = color
            self.frame = frame
            self.weight = weight
            self.compositing = compositing
            self.frameIsExact = frameIsExact
        }
    }

    /// Surface material: Liquid Glass, or a flat fill for the header
    /// capsules (user decision — the mock's `#333` look, no glass).
    public enum Style {
        case glass
        case flat(NSColor)
    }

    private var glyphs: [Glyph] = []
    /// Under the pointer: a fill that stands 4 pt inside the glass, as in the
    /// timer (owner 2026-12-20: the same on every round button).
    private let shade = HoverShade()
    private let cover = NSButton(title: "", target: nil, action: nil)
    private var action: (() -> Void)?
    private var style: Style = .glass
    private var surface: NSView?
    private var content: NSView?
    private var rendered: [(glyph: Glyph, view: NSView)] = []

    public init(frame: CGRect, glyphs: [Glyph], style: Style = .glass, action: (() -> Void)? = nil) {
        self.glyphs = glyphs
        self.style = style
        self.action = action
        super.init(frame: frame)
        wantsLayer = true
        buildSurface()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// A tint through the liquid glass (`NSGlassEffectView.tintColor`):
    /// `nil` keeps the clear glass.
    public var tint: NSColor? {
        didSet { Self.applyTint(tint, to: surface) }
    }

    public func setGlyphs(_ glyphs: [Glyph]) {
        guard self.glyphs.map(descriptor) != glyphs.map(descriptor) else { return }
        self.glyphs = glyphs
        renderGlyphs()
    }

    /// The rendered view of one glyph — for callers that animate it in place
    /// (symbol effects on the Slavik button's sync arrow).
    public func glyphView(at index: Int = 0) -> NSView? {
        rendered.indices.contains(index) ? rendered[index].view : nil
    }

    /// Re-centres the glyph views: a symbol effect or an image swap on a
    /// glyph view changes its fitting size without touching the frame.
    public func relayoutGlyphs() {
        positionGlyphs()
    }

    public func setAction(_ action: (() -> Void)?) {
        self.action = action
    }

    private func buildSurface() {
        let radius = bounds.height / 2
        let surface = Self.makeSurface(radius: radius, style: style)
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        addSubview(surface)
        self.surface = surface
        self.content = Self.contentView(of: surface)
        Self.applyTint(tint, to: surface)

        renderGlyphs()
    }

    private static func applyTint(_ tint: NSColor?, to surface: NSView?) {
        guard let tint else { return }
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.tintColor = tint
        }
    }

    override public func layout() {
        super.layout()
        surface?.frame = bounds
        content?.frame = surface?.bounds ?? bounds
        // Corner radius follows the final height.
        if let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = bounds.height / 2
        } else {
            surface?.layer?.cornerRadius = bounds.height / 2
        }
        positionGlyphs()
    }

    /// Dimmed and deaf, as a disabled button.
    public var isEnabled = true {
        didSet {
            cover.isEnabled = isEnabled
            content?.alphaValue = isEnabled ? 1 : 0.35
        }
    }

    @objc private func clicked() {
        shade.paint()
        action?()
    }

    private func renderGlyphs() {
        guard let content else { return }
        for (_, view) in rendered {
            view.removeFromSuperview()
        }
        shade.frame = content.bounds
        shade.autoresizingMask = [.width, .height]
        content.addSubview(shade, positioned: .below, relativeTo: nil)
        rendered = glyphs.map { glyph in
            let view = makeView(for: glyph)
            content.addSubview(view)
            return (glyph, view)
        }
        positionGlyphs()
        // A real button inside the glass, over the glyphs: the glass presses
        // under it and it fires on release, so the press is seen before
        // anything opens.
        shade.pressing = { [weak self] in self?.cover.isHighlighted == true }
        cover.target = self
        cover.action = #selector(clicked)
        cover.isBordered = false
        cover.isTransparent = true
        cover.frame = content.bounds
        cover.autoresizingMask = [.width, .height]
        cover.setAccessibilityElement(false)
        content.addSubview(cover)
    }

    private func positionGlyphs() {
        guard let content else { return }
        let height = content.bounds.height
        for (glyph, view) in rendered {
            let centerY = height - glyph.frame.midY
            let centerX = glyph.frame.midX
            if let field = view as? NSTextField {
                let fit = field.fittingSize
                let w = max(glyph.frame.width, fit.width)
                let h = max(glyph.frame.height, fit.height)
                view.frame = CGRect(
                    x: centerX - w / 2,
                    y: centerY - h / 2,
                    width: w,
                    height: h
                )
            } else if case .symbol = glyph.content, !glyph.frameIsExact {
                // A symbol is drawn at its configured point size, never
                // stretched into the design frame: stretching would thicken
                // the strokes away from the native toolbar weight.
                let fit = view.fittingSize
                view.frame = CGRect(
                    x: centerX - fit.width / 2,
                    y: centerY - fit.height / 2,
                    width: fit.width,
                    height: fit.height
                )
            } else {
                view.frame = CGRect(
                    x: glyph.frame.origin.x,
                    y: height - glyph.frame.origin.y - glyph.frame.height,
                    width: glyph.frame.width,
                    height: glyph.frame.height
                )
            }
        }
    }

    private func makeView(for glyph: Glyph) -> NSView {
        let view: NSView
        switch glyph.content {
        case .symbol(let name):
            let imageView = NSImageView(frame: .zero)
            // Point size + the glyph's weight = the native toolbar stroke.
            // The PUA text glyphs draw the same symbols with the text-style
            // (heavier) design, so native toolbar icons come from here.
            let configuration = NSImage.SymbolConfiguration(
                pointSize: glyph.size,
                weight: glyph.weight
            ).applying(NSImage.SymbolConfiguration(paletteColors: [glyph.color]))
            imageView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            imageView.imageScaling = .scaleProportionallyUpOrDown
            view = imageView

        case .image(let image):
            let imageView = NSImageView(frame: .zero)
            imageView.image = image
            imageView.imageScaling = .scaleProportionallyUpOrDown
            view = imageView

        case .text(let text):
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: glyph.size)
            field.textColor = glyph.color
            field.alignment = .center
            field.lineBreakMode = .byClipping
            view = field
        }
        // The traffic lights' glyphs sit on their buttons in a blending
        // mode, not as flat ink: the filter lets the button's color come
        // through the glyph. CAFilter is not exposed to Swift; the filter
        // name itself is accepted by the layer.
        if let compositing = glyph.compositing {
            view.wantsLayer = true
            view.layer?.compositingFilter = compositing
        }
        return view
    }

    private func descriptor(_ glyph: Glyph) -> String {
        let content: String
        switch glyph.content {
        case .symbol(let name): content = "s:\(name)"
        case .image(let image): content = "i:\(image.name() ?? String(describing: image.size))"
        case .text(let text): content = "t:\(text)"
        }
        return "\(content)|\(glyph.size)|\(glyph.color.description)|\(glyph.frame)|\(glyph.compositing ?? "")|\(glyph.frameIsExact)"
    }

    private static func makeSurface(radius: CGFloat, style: Style) -> NSView {
        if case .flat(let fill) = style {
            let view = NSView(frame: .zero)
            view.wantsLayer = true
            view.layer?.backgroundColor = fill.cgColor
            view.layer?.cornerRadius = radius
            view.layer?.masksToBounds = true
            return view
        }
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            if glass.responds(to: NSSelectorFromString("setUseReducedShadowRadius:")) {
                glass.setValue(true, forKey: "useReducedShadowRadius")
            }
            let content = NSView(frame: .zero)
            glass.contentView = content
            return glass
        }

        let fallback = NSVisualEffectView()
        fallback.material = .popover
        fallback.blendingMode = .withinWindow
        fallback.state = .active
        fallback.wantsLayer = true
        fallback.layer?.cornerRadius = radius
        fallback.layer?.masksToBounds = true
        fallback.layer?.borderWidth = 0.5
        fallback.layer?.borderColor = NSColor.separatorColor.cgColor
        return fallback
    }

    private static func contentView(of surface: NSView) -> NSView {
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            return glass.contentView ?? glass
        }
        return surface
    }
}

/// The inset hover fill of a round glass button. Takes no clicks.
// CUSTOM-VIEW: no system button style draws an inset hover on glass.
/// The grey under the pointer is burnt into the glass, not laid over it
/// (owner 2026-12-20; Radian uses linear burn, and its recording takes the
/// same 21 levels off every channel). Dark lays thin white over: an adding
/// filter is not applied over glass and painted the button near black.
@MainActor
public enum HoverBurn {
    public static func blend(_ view: NSView) {
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        view.layer?.compositingFilter = dark ? nil : CIFilter(name: "CILinearBurnBlendMode")
    }

    public static func color(for view: NSView, pressed: Bool) -> NSColor {
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let step: CGFloat = pressed ? 0.11 : 0.082
        return dark ? NSColor(white: 1, alpha: step) : NSColor(white: 1 - step, alpha: 1)
    }
}

public final class HoverShade: NSView {
    var pressing: () -> Bool = { false }
    private let shows: () -> Bool

    public init(shows: @escaping () -> Bool = { true }) {
        self.shows = shows
        super.init(frame: .zero)
        alphaValue = 0
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override public func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: 4, dy: 4)
        HoverBurn.color(for: self, pressed: pressing()).setFill()
        NSBezierPath(roundedRect: inner, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var hovered = false
    func paint() {
        alphaValue = hovered && shows() ? 1 : 0
        needsDisplay = true
    }

    override public func viewDidMoveToWindow() { HoverBurn.blend(self) }
    override public func viewDidChangeEffectiveAppearance() { HoverBurn.blend(self) }

    /// Back to rest, for a button that turns into something else.
    public func rest() {
        hovered = false
        paint()
    }

    override public func mouseEntered(with event: NSEvent) {
        hovered = true
        paint()
    }

    override public func mouseExited(with event: NSEvent) { rest() }
}

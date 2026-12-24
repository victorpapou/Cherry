import AppKit
import SwiftUI

/// A button whose press is streamed as ordinary mouse events instead of
/// NSButton's nested tracking loop. Interactive glass needs the sideways
/// drags in the normal event stream: inside the loop the capsule swells on
/// the down, but never flexes (owner 2026-12-21). The press stays held when
/// carried outside, so the button's hover ink behaves like the glass's own.
open class PressHoldButton: NSButton {
    /// The release, inside or out, after the click action had its chance.
    public var onEndPress: ((NSEvent) -> Void)?
    /// The hold itself, for transparent covers whose owner draws the press.
    public var onPressHoldChanged: ((Bool) -> Void)?
    private var held = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override public func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        held = true
        isHighlighted = true
        onPressHoldChanged?(true)
    }

    override public func mouseDragged(with event: NSEvent) {
        // Highlight is the press hold, not the hover under the pointer:
        // carried past the edge it still holds the ink until the release.
    }

    override public func mouseUp(with event: NSEvent) {
        guard held else { return }
        held = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isHighlighted = false
        onPressHoldChanged?(false)
        if isEnabled, inside { sendAction(action, to: target) }
        onEndPress?(event)
    }
}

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
    private let shade: HoverShade
    /// A real button inside the glass, over the glyphs: the glass presses
    /// under it and it fires on release, so the press is seen before
    /// anything opens. The release — inside or out — ends the ink's press
    /// hold.
    private final class PressCover: PressHoldButton {}
    private let cover = PressCover(title: "", target: nil, action: nil)
    private var action: (() -> Void)?
    private var style: Style = .glass
    private var surface: NSView?
    private var content: NSView?
    private var rendered: [(glyph: Glyph, view: NSView)] = []
    /// How far the hover fill stands inside the glass; 0 fills the button.
    public var hoverInset: CGFloat {
        didSet {
            shade.hoverPadding = hoverInset
            shade.needsDisplay = true
        }
    }

    public init(
        frame: CGRect, glyphs: [Glyph], style: Style = .glass,
        hoverInset: CGFloat = 4, action: (() -> Void)? = nil
    ) {
        self.glyphs = glyphs
        self.style = style
        self.action = action
        self.hoverInset = hoverInset
        self.shade = HoverShade(hoverPadding: hoverInset)
        super.init(frame: frame)
        wantsLayer = true
        buildSurface()
    }

    /// Whether the glass shows its fill under the pointer; the note player
    /// buttons have none (owner 2026-12-21).
    public var showsHoverShade = true {
        didSet { shade.paint() }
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
        retakePresencePlane()
    }

    /// Swaps the one glyph in place with the system's own transition — a
    /// symbol replaces its image as in a native toolbar button, a text
    /// cross-fades — and falls back to a plain redraw when there is nothing
    /// to change in place.
    ///
    /// `swapSymbol` takes over a symbol's swap (the app's own scale-and-blur);
    /// `numeric` makes a text change roll its digits, SwiftUI's `numericText`
    /// transition, the way the system animates a changing number.
    public func transitionGlyph(
        to glyph: Glyph, duration: CFTimeInterval,
        swapSymbol: ((NSImageView, NSImage) -> Void)? = nil, numeric: Double? = nil
    ) {
        guard glyphs.count == 1, rendered.count == 1, window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              descriptor(glyphs[0]) != descriptor(glyph)
        else {
            setGlyphs([glyph])
            return
        }
        let view = rendered[0].view
        switch (glyph.content, view) {
        case (.symbol(let name), let imageView as NSImageView):
            let configuration = NSImage.SymbolConfiguration(pointSize: glyph.size, weight: glyph.weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [glyph.color]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { setGlyphs([glyph]); return }
            if let swapSymbol {
                swapSymbol(imageView, image)
            } else {
                imageView.setSymbolImage(image, contentTransition: .replace)
            }
        case (.text(let text), _) where numeric != nil:
            let label: NumericLabelModel
            let host: NSHostingView<NumericLabel>
            if let existing = view as? NSHostingView<NumericLabel> {
                host = existing
                label = existing.rootView.model
            } else {
                label = NumericLabelModel(text: glyphs[0].textValue ?? text, value: numeric ?? 0)
                host = NSHostingView(rootView: NumericLabel(model: label, glyph: glyph))
                host.frame = view.frame
                content?.addSubview(host, positioned: .above, relativeTo: view)
                view.removeFromSuperview()
            }
            host.rootView.glyph = glyph
            withAnimation(.smooth(duration: duration)) {
                label.text = text
                label.value = numeric ?? 0
            }
            glyphs = [glyph]
            rendered = [(glyph, host)]
            positionGlyphs()
            return
        case (.text(let text), let field as NSTextField):
            field.wantsLayer = true
            let fade = CATransition()
            fade.type = .fade
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            field.layer?.add(fade, forKey: "glyphFade")
            field.stringValue = text
            field.font = .systemFont(ofSize: glyph.size, weight: glyph.weight)
            field.textColor = glyph.color
        default:
            setGlyphs([glyph])
            return
        }
        glyphs = [glyph]
        rendered = [(glyph, view)]
        positionGlyphs()
    }

    /// The rendered view of one glyph — for callers that animate it in place
    /// (symbol effects on a button's sync arrow).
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

    /// While the button comes or goes it is one plain layer — plate, rim,
    /// shadow and glyph together — and the glass, which takes neither a fade
    /// nor a blur, lives only at rest.
    public private(set) var presencePlane: CALayer?
    /// The plane's two pictures, the same: one to blur, one never filtered,
    /// which takes over before the glass comes back. A filtered layer is not
    /// drawn hair for hair, and the swap showed it.
    public private(set) var presenceSoft: CALayer?
    public private(set) var presenceSharp: CALayer?
    /// Room round the button for the shadow and the blur.
    public static let presenceMargin: CGFloat = 20

    /// Coming, not going: a click on the stand-in still counts.
    private var presenceComing = false
    private var pressedPlane = false

    /// Draws the button as it rests into the plane and puts the glass away.
    public func liftPresencePlane(coming: Bool) -> CALayer? {
        presenceComing = coming
        if let presencePlane {
            // Turned round with the glass already under it: away again.
            if surface?.isHidden == false {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                surface?.isHidden = true
                presenceSharp?.contents = shadowed
                CATransaction.commit()
            }
            return presencePlane
        }
        wantsLayer = true
        layoutSubtreeIfNeeded()
        guard let host = layer, let image = presenceImage(), let flat = presenceImage(shadow: false) else {
            return nil
        }
        shadowed = image
        shadowless = flat
        let plane = CALayer()
        plane.zPosition = 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plane.frame = bounds.insetBy(dx: -Self.presenceMargin, dy: -Self.presenceMargin)
        let soft = CALayer(), sharp = CALayer()
        for copy in [soft, sharp] {
            copy.frame = plane.bounds
            copy.contents = image
            copy.contentsScale = window?.backingScaleFactor ?? 2
            plane.addSublayer(copy)
        }
        presenceSoft = soft
        presenceSharp = sharp
        host.addSublayer(plane)
        surface?.isHidden = true
        CATransaction.commit()
        presencePlane = plane
        return plane
    }

    private var shadowed: CGImage?
    private var shadowless: CGImage?

    /// The glass back under the plane, which covers it whole and then fades
    /// off it: no frame where one is changed for the other. The glass brings
    /// its own shadow, so the plane's goes in the same transaction.
    public func revealUnderPresencePlane() {
        guard presencePlane != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.isHidden = false
        presenceSharp?.contents = shadowless
        CATransaction.commit()
    }

    /// The glass back, the plane gone, in one frame.
    public func dropPresencePlane() {
        guard let presencePlane else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.isHidden = false
        presencePlane.removeFromSuperlayer()
        CATransaction.commit()
        self.presencePlane = nil
        presenceSoft = nil
        presenceSharp = nil
    }

    /// The theme, the glyph, the size or the screen changed mid-flight: the
    /// picture is taken again, or the swap back would show the change.
    private func retakePresencePlane() {
        guard let presencePlane else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let revealed = surface?.isHidden == false
        surface?.isHidden = false
        if let image = presenceImage(), let flat = presenceImage(shadow: false) {
            shadowed = image
            shadowless = flat
            // Not `frame`: under a transform it would not be the layer's size.
            presencePlane.bounds.size = NSSize(
                width: bounds.width + 2 * Self.presenceMargin, height: bounds.height + 2 * Self.presenceMargin
            )
            presencePlane.position = CGPoint(x: bounds.midX, y: bounds.midY)
            for copy in [presenceSoft, presenceSharp] {
                copy?.frame = presencePlane.bounds
                copy?.contents = revealed && copy === presenceSharp ? flat : image
                copy?.contentsScale = window?.backingScaleFactor ?? 2
            }
        }
        surface?.isHidden = !revealed
        CATransaction.commit()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        retakePresencePlane()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        retakePresencePlane()
    }

    override public func mouseDown(with event: NSEvent) {
        guard presencePlane != nil else { return super.mouseDown(with: event) }
        pressedPlane = true
    }

    override public func mouseUp(with event: NSEvent) {
        guard pressedPlane else { return super.mouseUp(with: event) }
        pressedPlane = false
        if presenceComing, isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    /// The plane's picture: the resting look, the glyph taken from the very
    /// views that draw it, so the swap back shows nothing move.
    public func presenceImage(scale forced: CGFloat? = nil, shadow: Bool = true) -> CGImage? {
        guard let content, bounds.width > 0,
              let glyphs = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return nil }
        content.cacheDisplay(in: content.bounds, to: glyphs)
        let margin = Self.presenceMargin, scale = forced ?? window?.backingScaleFactor ?? 2
        let size = NSSize(width: bounds.width + 2 * margin, height: bounds.height + 2 * margin)
        guard let page = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        page.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: page)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let button = NSRect(x: margin, y: margin, width: bounds.width, height: bounds.height)
            // The resting glass stands half a point outside the button's own
            // bounds, its rim a hair of one pixel.
            let hair = 1 / scale
            let plate = button.insetBy(dx: -0.5, dy: -0.5)
            if let ctx = NSGraphicsContext.current?.cgContext { Self.drawPlate(ctx, plate, hair: hair, scale: scale, shadow: shadow) }
            // Over the plate: a plain `draw(in:)` copies, holes and all.
            _ = glyphs.draw(
                in: button, from: .zero, operation: .sourceOver, fraction: content.alphaValue,
                respectFlipped: true, hints: nil
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return page.cgImage
    }

    private static func drawPlate(_ ctx: CGContext, _ plate: NSRect, hair: CGFloat, scale: CGFloat, shadow: Bool) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let fill = CGGradient(
                  colorsSpace: space, colors: Palette.presenceFill.map(\.cgColor) as CFArray, locations: [0, 0.5, 1]
              ) else { return }
        // The shadow, only under the button, cast by the plate and then covered.
        if shadow {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -4 * scale), blur: 4 * scale, color: Palette.presenceShadow.cgColor
            )
            ctx.setFillColor(Palette.presenceFill[1].cgColor)
            ctx.fillEllipse(in: plate)
            ctx.restoreGState()
            // The glass also darkens the pixel just outside its rim. It goes
            // with the shadow: once the real glass stands under, it draws both.
            ctx.setStrokeColor(Palette.presenceHalo.cgColor)
            ctx.setLineWidth(hair / 2)
            ctx.strokeEllipse(in: plate.insetBy(dx: -hair / 4, dy: -hair / 4))
        }
        ctx.saveGState()
        ctx.addEllipse(in: plate)
        ctx.clip()
        ctx.drawLinearGradient(
            fill, start: CGPoint(x: plate.minX, y: plate.maxY), end: CGPoint(x: plate.minX, y: plate.minY),
            options: []
        )
        ctx.restoreGState()
        // The rim: thin wedges of the ring, each in the tone of its angle.
        ctx.saveGState()
        ctx.addEllipse(in: plate)
        ctx.addEllipse(in: plate.insetBy(dx: hair, dy: hair))
        ctx.clip(using: .evenOdd)
        let middle = CGPoint(x: plate.midX, y: plate.midY), reach = plate.width
        let wedges = 180, step = 2 * CGFloat.pi / CGFloat(wedges)
        for index in 0..<wedges {
            // Each runs a little under the next, so no seam shows between them.
            let from = CGFloat(index) * step, to = from + 1.5 * step, mid = from + step / 2
            ctx.setFillColor(rimTone(atSin: sin(mid), cos: cos(mid)))
            ctx.move(to: middle)
            ctx.addLine(to: CGPoint(x: middle.x + reach * cos(from), y: middle.y + reach * sin(from)))
            ctx.addLine(to: CGPoint(x: middle.x + reach * cos(to), y: middle.y + reach * sin(to)))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    private static func rimTone(atSin sine: CGFloat, cos cosine: CGFloat) -> CGColor {
        let degrees = atan2(abs(sine), abs(cosine)) * 180 / .pi
        let stops = Palette.presenceRim
        let next = stops.firstIndex { $0.degrees >= degrees } ?? stops.count - 1
        let low = stops[max(next - 1, 0)], high = stops[next]
        let part = high.degrees > low.degrees ? (degrees - low.degrees) / (high.degrees - low.degrees) : 0
        let from = sine > 0 ? low.top : low.bottom, to = sine > 0 ? high.top : high.bottom
        return (from.blended(withFraction: part, of: to) ?? to).cgColor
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
        if let presencePlane, presencePlane.bounds.width != bounds.width + 2 * Self.presenceMargin {
            retakePresencePlane()
        }
    }

    /// Dimmed and deaf, as a disabled button.
    public var isEnabled = true {
        didSet {
            cover.isEnabled = isEnabled
            content?.alphaValue = isEnabled ? 1 : 0.35
            retakePresencePlane()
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
        // The hover ink is drawn on the glass plane.
        shade.hoverPlane = self.surface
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
        shade.shows = { [weak self] in self?.showsHoverShade ?? true }
        cover.target = self
        cover.action = #selector(clicked)
        cover.onEndPress = { [weak self] _ in self?.shade.paint() }
        cover.isBordered = false
        // The search glass's own button — the one that stretches — is a
        // bordered-less button that is *not* transparent; a transparent one
        // keeps the press from the glass's interactive effect (owner
        // 2026-12-21: «?» stopped stretching). With no border, no title and
        // no image it still draws nothing.
        cover.isTransparent = false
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
            } else if view is NSHostingView<NumericLabel> {
                // The rolling digits fill the button; they centre themselves.
                view.frame = content.bounds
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
            field.font = .systemFont(ofSize: glyph.size, weight: glyph.weight)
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
        case .text(let text): content = "t:\(text):\(glyph.weight.rawValue)"
        }
        return "\(content)|\(glyph.size)|\(glyph.color.description)|\(glyph.frame)|\(glyph.compositing ?? "")|\(glyph.frameIsExact)"
    }

    private static func makeSurface(radius: CGFloat, style: Style) -> NSView {
        if case .flat(let fill) = style {
            let view = NSView(frame: .zero)
            view.wantsLayer = true
            view.layer?.backgroundColor = fill.cgColor
            view.layer?.cornerRadius = radius
            // A clear flat button has nothing to clip, and its hover ink must
            // blend with what is behind it, not with the empty view.
            view.layer?.masksToBounds = fill.alphaComponent > 0
            return view
        }
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            ButtonGlass.dress(glass)
            glass.cornerRadius = radius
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

/// The hover ink of a round glass button, one-to-one with Radian:
/// `hoverCapsule` (the rounded rect the ink fills), `hoverPadding`
/// (the inset), `hoverRadius`, `hoverPoint`, `hoverPlane`, the opacity
/// parameters (`unpressedOpacity`, `hoverOpacity`, `hoverFillOpacity`,
/// `hoverAlpha`) and `hoverFadeOut` (0 = instant).
// CUSTOM-VIEW: no system button style draws an inset hover on glass.
@MainActor
public enum HoverBurn {
    /// The unpressed hover fill opacity (Radian: `CGColorCreateGenericGray`
    /// with alpha 0.07 for the toolbar ink).
    public static let unpressedOpacity: CGFloat = 0.07
    /// The pressed hover fill opacity. Radian raises the pressed intensity
    /// through the layer's animated opacity; we raise the fill alpha (the
    /// press value agreed earlier).
    public static let hoverOpacity: CGFloat = 0.11
    /// The hovered fill opacity (alias of `hoverOpacity`).
    public static var hoverFillOpacity: CGFloat { hoverOpacity }
    /// The unpressed fill opacity (alias of `unpressedOpacity`).
    public static var hoverAlpha: CGFloat { unpressedOpacity }

    /// Whether the hover ink softens the glass: no — the ink is a plain
    /// plus-blend (`plusL`/`plusD`); the name stays for parity with Radian.
    public static func softensHover(for view: NSView) -> Bool {
        false
    }

    /// How the ink blends with the glass, one-to-one with Radian's toolbar
    /// ink (disassembly of `ShellToolbarButton`, 0x1006569d0): the layer's
    /// `compositingFilter` is the CA filter *name* — dark: `"plusL"`
    /// (plus lighter, the ink adds light), light: `"plusD"`; the fill is
    /// `CGColorCreateGenericGray(dark ? 1.0 : 0.0, 0.07)` — white ink in the
    /// dark theme, black in the light one.
    public static func blend(_ view: NSView) {
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        view.layer?.compositingFilter = dark ? "plusL" : "plusD"
    }

    public static func color(for view: NSView, pressed: Bool) -> NSColor {
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let alpha: CGFloat = pressed ? hoverOpacity : unpressedOpacity
        return NSColor(white: dark ? 1 : 0, alpha: alpha)
    }
}

public final class HoverShade: NSView {
    public var pressing: () -> Bool = { false }
    public var shows: () -> Bool = { true }

    /// The view the hover ink burns into (Radian `hoverPlane`).
    public var hoverPlane: NSView?
    var hoverPadding: CGFloat = 4 {
        didSet { needsDisplay = true }
    }
    var unpressedOpacity: CGFloat = HoverBurn.unpressedOpacity
    var hoverOpacity: CGFloat = HoverBurn.hoverOpacity
    var hoverFillOpacity: CGFloat { hoverOpacity }
    var hoverAlpha: CGFloat { unpressedOpacity }
    var softensHover: Bool { HoverBurn.softensHover(for: self) }
    var hoverFadeOut: TimeInterval = 0
    var isPressed: Bool { pressing() }
    var pressed: Bool { pressing() }

    public init(hoverPadding: CGFloat = 4, shows: @escaping () -> Bool = { true }) {
        self.hoverPadding = hoverPadding
        self.shows = shows
        super.init(frame: .zero)
        alphaValue = 0
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The capsule: the rounded rect the hover ink fills, inset by hoverPadding.
    var hoverCapsule: NSBezierPath {
        let inner = bounds.insetBy(dx: hoverPadding, dy: hoverPadding)
        return NSBezierPath(roundedRect: inner, xRadius: inner.height / 2, yRadius: inner.height / 2)
    }

    /// The corner radius of the hover capsule.
    var hoverRadius: CGFloat {
        (bounds.insetBy(dx: hoverPadding, dy: hoverPadding).height) / 2
    }

    /// The center of the hover capsule.
    var hoverPoint: CGPoint {
        let inner = bounds.insetBy(dx: hoverPadding, dy: hoverPadding)
        return CGPoint(x: inner.midX, y: inner.midY)
    }

    /// The tracking area that watches the pointer.
    var hoverArea: NSTrackingArea? { trackingAreas.first }

    override public func draw(_ dirtyRect: NSRect) {
        HoverBurn.color(for: self, pressed: pressing()).setFill()
        hoverCapsule.fill()
    }

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// How the ink fades in and out. Set once by the app (YattApp) to its
    /// Motion fade — hovers are always eased (owner 2026-12-13); the default
    /// lands instantly, for tests and bare targets.
    public static var fade: (NSView, CGFloat) -> Void = { view, alpha in
        view.alphaValue = alpha
    }

    private var hovered = false
    public func paint() {
        // The ink shows only when the pointer is really on the button:
        // hidden ancestors, overlays and closed sidebars never glow. But a
        // press in progress holds the ink even past the button's edge and
        // past the window's — the glass keeps its stretch (owner 2026-12-21).
        let target: CGFloat = hovered && (pressing() || isReallyUnderPointer()) ? 1 : 0
        Self.fade(self, target)
        needsDisplay = true
    }

    // Window events: the hover answers the window, not only the pointer —
    // an inactive window never shows ink, a key window re-checks the
    // pointer when it comes back (owner 2026-12-21).
    private var windowObservers: [NSObjectProtocol] = []

    private func observeWindow() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
        guard let window else { return }
        let center = NotificationCenter.default
        let events: [(Notification.Name, Selector)] = [
            (NSWindow.didBecomeKeyNotification, #selector(windowBecameKey)),
            (NSWindow.didResignKeyNotification, #selector(windowResignedKey)),
            (NSWindow.didChangeBackingPropertiesNotification, #selector(windowAppearanceChanged)),
            (NSWindow.didMoveNotification, #selector(windowLayoutChanged)),
            (NSWindow.didResizeNotification, #selector(windowLayoutChanged)),
            (NSWindow.didEndLiveResizeNotification, #selector(windowLayoutChanged)),
            (NSWindow.didDeminiaturizeNotification, #selector(windowLayoutChanged)),
            (NSWindow.willEnterFullScreenNotification, #selector(windowLayoutChanged)),
            (NSWindow.didExitFullScreenNotification, #selector(windowLayoutChanged)),
        ]
        for (name, action) in events {
            windowObservers.append(center.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.performSelectorIfPossible(action) }
            })
        }
    }

    @objc private func windowBecameKey() { syncHover() }
    @objc private func windowResignedKey() { rest() }
    @objc private func windowAppearanceChanged() {
        HoverBurn.blend(self)
        needsDisplay = true
    }
    @objc private func windowLayoutChanged() { syncHover() }

    private func performSelectorIfPossible(_ action: Selector) {
        if responds(to: action) { perform(action) }
    }

    /// Whether the pointer is *really* on this button: the window is key
    /// and visible, no ancestor is hidden, the point lands in the visible
    /// rect, and the hierarchy under the pointer actually reaches this
    /// button — a button behind a closed sidebar, under an overlay or
    /// simply covered by other content never shows ink (Radian's
    /// `allowsHover`/`hoverTracking` state; owner 2026-12-21).
    func isReallyUnderPointer() -> Bool {
        guard let window, window.isKeyWindow, window.isVisible, shows() else { return false }
        var ancestor: NSView? = self
        while let view = ancestor {
            if view.isHidden { return false }
            ancestor = view.superview
        }
        let point = window.convertFromScreen(
            NSRect(origin: NSEvent.mouseLocation, size: .zero)
        ).origin
        let local = convert(point, from: nil)
        guard visibleRect.contains(local) else { return false }
        // The ink is hit-test transparent, so the view under the pointer is
        // one of the button's own views (the press cover on top, a glyph)
        // or the glass plane: the hover shows only when that view belongs
        // to the ink's own container — a button behind a closed sidebar,
        // under an overlay or just covered by other content never glows.
        // hitTest takes the point in window coordinates, from the window's
        // own root: the toolbar's buttons live in the titlebar, outside
        // `contentView`.
        guard let host = superview,
              let root = window.contentView?.superview ?? window.contentView,
              let under = root.hitTest(point)
        else { return false }
        return under === host || under === hoverPlane || under.isDescendant(of: host)
    }

    /// Checks where the pointer really is: after key, miniaturize, move or
    /// resize the tracking areas may have missed the transition. A press in
    /// progress is left alone — its ink goes when the press ends.
    private func syncHover() {
        guard !pressing() else { return }
        let inside = isReallyUnderPointer()
        if inside != hovered {
            hovered = inside
            paint()
        }
    }

    override public func viewDidMoveToWindow() {
        HoverBurn.blend(self)
        observeWindow()
    }
    override public func viewDidChangeEffectiveAppearance() {
        HoverBurn.blend(self)
        needsDisplay = true
    }

    /// Hidden (with its button, or with the glass while the button flies) it
    /// lets go of the hover at once: no ink left to jump out on the way back.
    override public func viewDidHide() {
        super.viewDidHide()
        hovered = false
        alphaValue = 0
        Self.fade(self, 0)
    }

    /// Back under a resting pointer the ink fades in as on any hover.
    override public func viewDidUnhide() {
        super.viewDidUnhide()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.syncHover() }
        }
    }

    /// Back to rest, for a button that turns into something else.
    public func rest() {
        hovered = false
        paint()
    }

    override public func mouseEntered(with event: NSEvent) {
        hovered = isReallyUnderPointer()
        paint()
    }

    override public func mouseExited(with event: NSEvent) {
        // Pressed and carried out of the button or past the window's edge:
        // the ink stays while the press holds; when the press ends, the
        // release paints the fade (owner 2026-12-21).
        if pressing() { return }
        rest()
    }
}


/// What a rolling-digits label shows now.
final class NumericLabelModel: ObservableObject {
    @Published var text: String
    @Published var value: Double
    init(text: String, value: Double) {
        self.text = text
        self.value = value
    }
}

/// A text glyph that animates its digits as the system does: the SwiftUI
/// `numericText` content transition inside the button.
struct NumericLabel: View {
    @ObservedObject var model: NumericLabelModel
    var glyph: GlassButton.Glyph

    var body: some View {
        Text(model.text)
            .font(.system(size: glyph.size, weight: Font.Weight(glyph.weight)))
            .foregroundColor(Color(nsColor: glyph.color))
            .contentTransition(.numericText(value: model.value))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension Font.Weight {
    init(_ weight: NSFont.Weight) {
        switch weight {
        case .bold: self = .bold
        case .semibold: self = .semibold
        case .medium: self = .medium
        case .regular: self = .regular
        default: self = .regular
        }
    }
}

extension GlassButton.Glyph {
    var textValue: String? {
        if case .text(let text) = content { return text }
        return nil
    }
}

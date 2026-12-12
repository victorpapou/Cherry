import AppKit
import CoreImage

/// One pass of the progressive blur under the toolbar: a blur of what lies
/// behind, faded out downwards by a gradient mask. Stronger passes end higher
/// up, so the page gets softer the further under the toolbar it goes.
final class EdgeBlur: NSView {
    /// Radius, and how far down from the top the pass is whole and gone.
    static let passes: [(radius: CGFloat, whole: CGFloat, gone: CGFloat)] = [
        (3, 0.55, 1), (8, 0.35, 0.75), (16, 0.15, 0.55),
    ]
    private let fade = CAGradientLayer()

    init(radius: CGFloat, whole: CGFloat, gone: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.masksToBounds = true
        backgroundFilters = [CIFilter(
            name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]
        )].compactMap { $0 }
        // Layer y is up in an unflipped view.
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: Double(whole)), NSNumber(value: Double(gone))]
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        fade.frame = bounds
    }
}

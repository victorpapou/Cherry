import AppKit
import CherryUI

/// A line in the system's separator colour. AppKit's own (`NSBox.separator`)
/// is a point thick whatever its frame, so this is the same box, filled.
final class Hairline: NSBox {
    init() {
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        contentViewMargins = .zero
        fillColor = Palette.divider
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Half a point, a whole pixel on any screen.
    static func width(in view: NSView) -> CGFloat {
        width(scale: view.window?.backingScaleFactor ?? 2)
    }

    static func width(scale: CGFloat) -> CGFloat { max(Layout.hairline, 1 / scale) }

    /// The nearest place where a pixel begins.
    static func snap(_ value: CGFloat, in view: NSView) -> CGFloat {
        let scale = view.window?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }
}

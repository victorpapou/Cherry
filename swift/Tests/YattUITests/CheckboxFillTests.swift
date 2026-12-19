import XCTest
import YattUI

/// The unchecked-checkbox fill is a translucent ink (owner 2026-12-18):
/// white 9.5 % on dark, black 9.5 % on light — the ground shows through.
/// The neutral shade is pinned anyway: over the column backgrounds the
/// composite lands on the old opaque values (dark `#333333` over `#1E1E1E`,
/// light `#E6E6E6` over near-white). The placeholder checkbox stays
/// fill-less (verified visually; this test pins the token values).
final class CheckboxFillTests: XCTestCase {
    private func resolved(_ appearance: NSAppearance) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        // The dynamic resolution happens at conversion time: convert to RGB
        // while the target appearance is current, not afterwards.
        var result = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        appearance.performAsCurrentDrawingAppearance {
            guard let color = Palette.checkboxOffFill.usingColorSpace(.deviceRGB) else { return }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            result = (red, green, blue, alpha)
        }
        return result
    }

    /// The ink composited over a backdrop, as the checkbox actually draws.
    private func composite(_ appearance: NSAppearance, over backdrop: NSColor) -> CGFloat {
        let (r, _, _, a) = resolved(appearance)
        var bg: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            if let color = backdrop.usingColorSpace(.deviceRGB) { bg = color.redComponent }
        }
        return r * a + bg * (1 - a)
    }

    func testDarkIsTranslucentWhiteInk() {
        let (r, g, b, a) = resolved(NSAppearance(named: .darkAqua)!)
        XCTAssertEqual(r, 1, accuracy: 0.001)
        XCTAssertEqual(g, 1, accuracy: 0.001)
        XCTAssertEqual(b, 1, accuracy: 0.001)
        XCTAssertEqual(a, 0.095, accuracy: 0.001)
        // Owner requirement: the fill sits *above* the column background
        // (controlBackgroundColor) in dark, not below — the composite keeps
        // the old `#333333` shade.
        let fill = composite(NSAppearance(named: .darkAqua)!, over: .controlBackgroundColor)
        XCTAssertGreaterThan(fill, 0x1E / 255.0)
        XCTAssertEqual(fill, 0x33 / 255.0, accuracy: 0.02)
    }

    func testLightIsTranslucentBlackInk() {
        let (r, g, b, a) = resolved(NSAppearance(named: .aqua)!)
        XCTAssertEqual(r, 0, accuracy: 0.001)
        XCTAssertEqual(g, 0, accuracy: 0.001)
        XCTAssertEqual(b, 0, accuracy: 0.001)
        XCTAssertEqual(a, 0.095, accuracy: 0.001)
        // Owner requirement: visible on the near-white column background —
        // the composite keeps the old `#E6E6E6` shade.
        let fill = composite(NSAppearance(named: .aqua)!, over: .controlBackgroundColor)
        XCTAssertLessThan(fill, 0xE6 / 255.0 + 0.02)
        XCTAssertLessThan(fill, 1 - 0.05)
    }
}

import AppKit
import CoreImage
import XCTest
@testable import YattApp

/// The handle's tone is a pure filter chain, so it is rendered here the way
/// the layer applies it: a patch of the picture in, the pill cut out.
@MainActor
final class ResizeHandleToneTests: XCTestCase {
    private let width = Int(ResizeHandle.lookWidth)
    private let height = 72
    private let context = CIContext()
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Backdrop pixels in, the filter chain's output out, both as 8-bit RGBA
    /// with row 0 at the top.
    func tone(of color: (Int, Int) -> NSColor) -> (pixels: [UInt8], backdrop: [UInt8]) {
        var backdrop = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y).usingColorSpace(.sRGB)!
                let i = (y * width + x) * 4
                backdrop[i] = UInt8((c.redComponent * 255).rounded())
                backdrop[i + 1] = UInt8((c.greenComponent * 255).rounded())
                backdrop[i + 2] = UInt8((c.blueComponent * 255).rounded())
                backdrop[i + 3] = 255
            }
        }
        // CIImage reads its bitmap bottom-up; flip so row 0 stays the top.
        let image = CIImage(
            bitmapData: Data(backdrop), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
            format: .RGBA8, colorSpace: space
        ).transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(height)))
        var toned = image
        for filter in ResizeHandle.toneFilters() {
            filter.setValue(toned, forKey: kCIInputImageKey)
            toned = filter.outputImage ?? toned
        }
        toned = toned.cropped(to: image.extent)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        context.render(toned, toBitmap: &out, rowBytes: width * 4, bounds: image.extent, format: .RGBA8, colorSpace: space)
        return (out, backdrop)
    }

    /// The pill's pixels: lowest, highest tone and the backdrop's mean luma.
    private func pill(_ result: (pixels: [UInt8], backdrop: [UInt8])) -> (low: CGFloat, high: CGFloat, backdrop: CGFloat) {
        let margin = Int(ResizeHandle.lookMargin)
        let left = width - 8
        var low: CGFloat = 1, high: CGFloat = 0, back: CGFloat = 0, count: CGFloat = 0
        for row in margin..<(height - margin) {
            for x in left..<left + 5 {
                let i = (row * width + x) * 4
                let tone = CGFloat(result.pixels[i]) / 255
                low = min(low, tone)
                high = max(high, tone)
                back += (0.2126 * CGFloat(result.backdrop[i]) + 0.7152 * CGFloat(result.backdrop[i + 1])
                    + 0.0722 * CGFloat(result.backdrop[i + 2])) / 255
                count += 1
            }
        }
        return (low, high, back / count)
    }

    func test_the_tone_is_even_across_an_edge_under_the_bar() {
        let edge = width - 8 + 2
        let green = NSColor(srgbRed: 0.2, green: 0.8, blue: 0.3, alpha: 1)
        let blackGreen = pill(tone { x, _ in x < edge ? .black : green })
        XCTAssertLessThan(blackGreen.high - blackGreen.low, 0.15, "a sharp edge under the bar shows through it")
        let whiteBlack = pill(tone { x, _ in x < edge ? .white : .black })
        XCTAssertLessThan(whiteBlack.high - whiteBlack.low, 0.15)
        let motley = pill(tone { x, y in
            NSColor(hue: CGFloat((x * 7 + y * 3) % 17) / 17, saturation: 0.9, brightness: CGFloat((x + y) % 5) / 5 + 0.2, alpha: 1)
        })
        XCTAssertLessThan(motley.high - motley.low, 0.15, "a motley picture under the bar")
    }

    func test_the_bar_never_melts_into_a_flat_backdrop() {
        for step in 0...20 {
            let grey = CGFloat(step) / 20
            let flat = pill(tone { _, _ in NSColor(srgbRed: grey, green: grey, blue: grey, alpha: 1) })
            // Only the turn itself, a narrow band of backdrops, may come near.
            if abs(flat.low - flat.backdrop) < 0.18 {
                XCTAssertTrue((0.35...0.65).contains(grey), "melts into grey \(grey): bar \(flat.low), backdrop \(flat.backdrop)")
            }
        }
    }

    /// With CHERRY_TONE_SHOT set: the cases as a picture, backdrop with the
    /// bar as it would stand on it (for a human to look at).
    func test_render_the_cases_when_asked() throws {
        guard let path = ProcessInfo.processInfo.environment["CHERRY_TONE_SHOT"] else { return }
        let edge = width - 8 + 2
        let green = NSColor(srgbRed: 0.2, green: 0.8, blue: 0.3, alpha: 1)
        let cases: [(String, (Int, Int) -> NSColor)] = [
            ("black | green", { x, _ in x < edge ? .black : green }),
            ("white | black", { x, _ in x < edge ? .white : .black }),
            ("motley", { x, y in NSColor(hue: CGFloat((x * 7 + y * 3) % 17) / 17, saturation: 0.9, brightness: CGFloat((x + y) % 5) / 5 + 0.2, alpha: 1) }),
            ("light grey", { _, _ in NSColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1) }),
            ("mid grey", { _, _ in NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1) }),
            ("dark grey", { _, _ in NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1) }),
            ("gradient", { x, y in NSColor(srgbRed: CGFloat(y) / 72, green: CGFloat(y) / 72, blue: CGFloat(y) / 72, alpha: 1) }),
        ]
        let scale = 5, gap = 8
        let result = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: cases.count * (width * scale + gap) + gap, pixelsHigh: height * scale + 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        NSColor(white: 0.92, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: result.pixelsWide, height: result.pixelsHigh).fill()
        for (n, item) in cases.enumerated() {
            let made = tone(of: item.1)
            let left = gap + n * (width * scale + gap)
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    let inPill = x >= width - 8 && x < width - 3 && y >= Int(ResizeHandle.lookMargin) && y < height - Int(ResizeHandle.lookMargin)
                    let px = inPill ? made.pixels : made.backdrop
                    NSColor(srgbRed: CGFloat(inPill ? px[i] : made.backdrop[i]) / 255,
                            green: CGFloat(inPill ? px[i] : made.backdrop[i + 1]) / 255,
                            blue: CGFloat(inPill ? px[i] : made.backdrop[i + 2]) / 255, alpha: 1).setFill()
                    NSRect(x: left + x * scale, y: 40 + (height - 1 - y) * scale, width: scale, height: scale).fill()
                }
            }
            (item.0 as NSString).draw(at: NSPoint(x: left, y: 10), withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
        }
        NSGraphicsContext.restoreGraphicsState()
        try result.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}

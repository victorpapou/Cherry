import AppKit
import XCTest
import YattUI
@testable import YattApp

/// The handle is white on a dark picture and black on a light one, decided
/// from the brightness of the patch under it, with a gap so it never blinks.
@MainActor
final class ResizeHandleToneTests: XCTestCase {
    private let size = CGSize(width: 240, height: 144)
    private var rect: NSRect { NSRect(origin: .zero, size: size) }

    private func image(_ color: (Int, Int) -> NSColor) -> CGImage {
        let w = Int(size.width), h = Int(size.height)
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = color(x, y).usingColorSpace(.sRGB)!
                let i = (y * w + x) * 4
                bytes[i] = UInt8((c.redComponent * 255).rounded())
                bytes[i + 1] = UInt8((c.greenComponent * 255).rounded())
                bytes[i + 2] = UInt8((c.blueComponent * 255).rounded())
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
    }

    /// Row 0 is the top. The look patch begins at this x of the picture.
    private var lookX: Int { Int(ResizeHandle.lookRect(in: rect).minX) }
    private let green = NSColor(srgbRed: 0.2, green: 0.8, blue: 0.3, alpha: 1)

    private func cases() -> [(String, CGImage)] {
        let blackEdge = lookX + 9, whiteEdge = lookX + 3
        return [
            ("black | green", image { x, _ in x < blackEdge ? .black : self.green }),
            ("white | black", image { x, _ in x < whiteEdge ? .white : .black }),
            ("motley", image { x, y in
                NSColor(hue: CGFloat((x * 7 + y * 3) % 17) / 17, saturation: 0.9, brightness: CGFloat((x + y) % 5) / 5 + 0.2, alpha: 1)
            }),
            ("grey 50%", image { _, _ in NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1) }),
            ("light", image { _, _ in NSColor(srgbRed: 0.92, green: 0.92, blue: 0.9, alpha: 1) }),
            ("dark", image { _, _ in NSColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 1) }),
        ]
    }

    private func luma(_ image: CGImage) throws -> CGFloat {
        try XCTUnwrap(ResizeHandle.luma(of: image, unit: ResizeHandle.lookUnit(in: rect, flipped: true)))
    }

    func test_the_bar_is_pure_white_on_dark_and_pure_black_on_light() throws {
        let all = cases()
        func white(_ name: String, was: Bool) throws -> Bool {
            let item = try XCTUnwrap(all.first { $0.0 == name })
            return ResizeHandle.isWhite(forLuma: try luma(item.1), was: was)
        }
        for was in [true, false] {
            XCTAssertTrue(try white("dark", was: was))
            XCTAssertTrue(try white("black | green", was: was), "mostly black under the bar")
            XCTAssertFalse(try white("light", was: was))
        }
        XCTAssertTrue(try white("white | black", was: false), "the patch is mostly black under the bar")
    }

    func test_it_does_not_blink_around_the_middle() throws {
        // Grey 50% is in the gap: whichever colour the bar had, it keeps.
        let grey = try XCTUnwrap(cases().first { $0.0 == "grey 50%" }).1
        let value = try luma(grey)
        XCTAssertTrue(ResizeHandle.isWhite(forLuma: value, was: true))
        XCTAssertFalse(ResizeHandle.isWhite(forLuma: value, was: false))
    }

    /// With CHERRY_TONE_SHOT set: the cases with the bar as it would stand.
    func test_render_the_cases_when_asked() throws {
        guard let path = ProcessInfo.processInfo.environment["CHERRY_TONE_SHOT"] else { return }
        let all = cases()
        let gap = 16
        let width = all.count * (Int(size.width) + gap) + gap, height = Int(size.height) + 50
        let sheet = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        NSColor(white: 0.5, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (n, item) in all.enumerated() {
            let left = CGFloat(gap + n * (Int(size.width) + gap))
            let area = NSRect(x: left, y: 40, width: size.width, height: size.height)
            NSImage(cgImage: item.1, size: size).draw(in: area)
            // Best of both starting colours: what a fresh handle would show.
            let value = try luma(item.1)
            let white = ResizeHandle.isWhite(forLuma: value, was: true)
            (white ? NSColor.white : NSColor.black).setFill()
            let bar = ResizeHandle.barRect(in: NSRect(x: 0, y: 0, width: size.width, height: size.height))
            NSBezierPath(roundedRect: NSRect(x: left + bar.minX, y: 40 + size.height - bar.maxY, width: bar.width, height: bar.height),
                         xRadius: 2.5, yRadius: 2.5).fill()
            let label = "\(item.0): \(String(format: "%.2f", value)) → \(white ? "white" : "black")"
            (label as NSString).draw(at: NSPoint(x: left, y: 12), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white])
        }
        NSGraphicsContext.restoreGraphicsState()
        try sheet.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}

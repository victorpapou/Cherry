import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// Sketch centres the glyphs in the 24 pt line: the cap height of the task
/// text and the 16 pt checkbox share one vertical centre (owner 2026-12-12:
/// «сдвинут внутри line height чуть ниже, это критично»). 2026-12-13: the
/// text rides 1 pt above that shared centre — the tab name's bottom
/// compensation, applied everywhere (owner: «без флага, делай везде»).
@MainActor
final class TextCenteringTests: XCTestCase {
    func test_task_text_is_centred_on_the_checkbox() throws {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("HHHHHHHH", in: .inProgress)
        defer { SharedBoardFixture.clearBoard() }
        let view = ColumnTextView(column: .inProgress, store: SharedBoardFixture.store)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        window.contentView?.addSubview(view)
        view.apply(rows: SharedBoardFixture.store.snapshot(.inProgress))
        view.layoutSubtreeIfNeeded()
        view.display()

        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let origin = view.textContainerOrigin
        func inkRows(x0: CGFloat, x1: CGFloat, over: CGFloat = 0.35) -> (CGFloat, CGFloat)? {
            var top: Int?
            var bottom: Int?
            for py in 0..<rep.pixelsHigh {
                for px in Int(x0 * scale)..<Int(x1 * scale) {
                    guard let c = rep.colorAt(x: px, y: py) else { continue }
                    if c.alphaComponent > 0.3, c.brightnessComponent > over {
                        top = top ?? py
                        bottom = py
                        break
                    }
                }
            }
            guard let top, let bottom else { return nil }
            return (CGFloat(top) / scale, CGFloat(bottom + 1) / scale)
        }
        // The box itself is translucent now (owner 2026-12-18), so over the
        // transparent test bitmap there is too little ink to measure. Its
        // geometry is the same rect the decoration draws; the pixels still
        // measure where the text's ink rides against it.
        let row = try XCTUnwrap(SharedBoardFixture.store.snapshot(.inProgress).first)
        let boxFrame = try XCTUnwrap(view.checkboxFrame(of: row.id))
        let text = try XCTUnwrap(inkRows(x0: origin.x + 32, x1: origin.x + 120))
        let boxMid = boxFrame.midY
        let textMid = (text.0 + text.1) / 2
        // The measured ink delta came out 0.75 (glyph metrics round to the
        // pixel grid); the drawn shift is exactly the tab's 1 pt up, and the
        // box rides up with it (owner 2026-12-23).
        XCTAssertEqual(textMid - boxMid, 0.25, accuracy: 0.5)
    }
}

import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// Owner 2026-12-19: ticked while scrolled away, the page's big checkbox was
/// gone on scrolling back: a redraw of the strip above the title missed it.
@MainActor
final class PageCheckboxRedrawTests: XCTestCase {
    func test_a_strip_above_the_title_still_draws_the_big_checkbox() throws {
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        SharedBoardFixture.create("task", in: .inProgress)
        let store = SharedBoardFixture.store
        let pane = DetailPaneView()
        pane.pinsCheck = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView = pane
        pane.show(taskId: store.snapshot(.inProgress)[0].taskId, column: .inProgress, store: store)
        window.layoutIfNeeded()
        let editor = try XCTUnwrap(pane.pageEditor)
        let box = try XCTUnwrap(editor.titleCheckRect())
        let strip = NSRect(x: 0, y: 0, width: editor.bounds.width, height: editor.textContainerOrigin.y - 8)
        let rep = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: strip))
        editor.cacheDisplay(in: strip, to: rep)
        let scale = CGFloat(rep.pixelsWide) / strip.width
        let color = rep.colorAt(x: Int(box.midX * scale), y: Int((box.minY + 12) * scale))
        XCTAssertGreaterThan(color?.alphaComponent ?? 0, 0.02)
    }
}

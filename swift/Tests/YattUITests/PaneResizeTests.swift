import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// The inspector pane is dragged between 350 and 600 pt (owner 2026-12-12).
@MainActor
final class PaneResizeTests: XCTestCase {
    func test_divider_moves_the_pane_between_its_bounds() throws {
        let scene = MainWindowFactory.make(
            store: SharedBoardFixture.store, paneWidth: Layout.paneMinWidth,
            collapsed: false, autosave: true
        )
        scene.window.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 800), display: false)
        scene.window.layoutIfNeeded()
        scene.window.layoutIfNeeded()
        let split = scene.split.splitView
        // The last one: the sidebar, when it is on, stands first.
        let pane = try XCTUnwrap(split.arrangedSubviews.last)
        let start = pane.frame.width
        split.setPosition(split.bounds.width - 520, ofDividerAt: split.arrangedSubviews.count - 2)
        scene.window.layoutIfNeeded()
        XCTAssertEqual(start, Layout.paneMinWidth, accuracy: 2)
        XCTAssertEqual(pane.frame.width, 520, accuracy: 2)
    }
}

import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// The native toolbar (owner decision 2026-12-12: «да, nstoolbar»): the
/// system's unified bar holds the search glass at the trailing edge of the
/// main area; the header stays in the board below the bar (owner: «он в
/// макете идет ПОСЛЕ тулбара»), and the pane's toggle/close live in the
/// bar's own section after the system's inspector tracking separator — the
/// toggle at the pane's leading edge, the close at its trailing edge.
@MainActor
final class ToolbarTests: XCTestCase {
    private func makeScene(collapsed: Bool) -> MainWindowFactory.Scene {
        let scene = MainWindowFactory.make(
            store: SharedBoardFixture.store,
            paneWidth: Layout.paneWidth,
            collapsed: collapsed,
            autosave: false
        )
        scene.window.setContentSize(NSSize(width: 1280, height: 800))
        scene.window.layoutIfNeeded()
        scene.window.layoutIfNeeded()
        return scene
    }

    func test_the_window_has_a_unified_toolbar() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        XCTAssertEqual(scene.window.toolbarStyle, .unified)
        XCTAssertEqual(toolbar.displayMode, .iconOnly)
    }

    func test_the_bar_leads_with_search_and_keeps_the_header_out() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        // The header is not in the bar: it is the board's row under it.
        XCTAssertFalse(ids.contains("yatt.header"))
        // The base strip: flexible space, then the search at the trailing
        // edge of the main area.
        let flex = try XCTUnwrap(
            ids.firstIndex(of: NSToolbarItem.Identifier.flexibleSpace.rawValue)
        )
        let search = try XCTUnwrap(ids.firstIndex(of: "yatt.search"))
        XCTAssertLessThan(flex, search)
    }

    func test_the_pane_section_follows_the_system_separator() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        let search = try XCTUnwrap(ids.firstIndex(of: "yatt.search"))
        let separator = try XCTUnwrap(
            ids.firstIndex(of: "NSToolbarInspectorTrackingSeparatorItemIdentifier"),
            "the system's inspector tracking separator must be in the bar"
        )
        let toggle = try XCTUnwrap(ids.firstIndex(of: "yatt.paneToggle"))
        let close = try XCTUnwrap(ids.firstIndex(of: "yatt.paneClose"))
        // Search (main area) → separator → toggle → close: the toggle sits
        // at the pane's leading edge, the close at its trailing edge — not
        // together at the window's corner (owner feedback 2026-12-12).
        XCTAssertLessThan(search, separator)
        XCTAssertLessThan(separator, toggle)
        XCTAssertLessThan(toggle, close)
        // The pane's buttons are 36 × 36 glass capsules inside their padded
        // hosts (spaces repeat in the bar — base and section each have one —
        // so no unique-keyed map).
        let item = { (id: String) in toolbar.items.first { $0.itemIdentifier.rawValue == id } }
        for id in ["yatt.paneToggle", "yatt.paneClose"] {
            let host = try XCTUnwrap(item(id)?.view)
            let button = try XCTUnwrap(host.subviews.first)
            XCTAssertEqual(button.bounds.width, Layout.titlebarItemSize, accuracy: 2)
            XCTAssertEqual(button.bounds.height, Layout.titlebarItemSize, accuracy: 2)
        }
    }

    func test_the_pane_section_is_taken_off_when_the_pane_shuts() throws {
        // A launch with a shut pane has the base strip only; opening the
        // pane inserts its section (v1: «Hidden while it is shut»).
        let scene = makeScene(collapsed: true)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        var ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertFalse(ids.contains("yatt.paneToggle"))
        XCTAssertFalse(ids.contains("yatt.paneClose"))
        XCTAssertFalse(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))

        scene.split.toggleInspector(nil)
        _ = RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertTrue(ids.contains("yatt.paneToggle"))
        XCTAssertTrue(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))
    }
}

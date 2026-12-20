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

    func test_the_bar_keeps_search_and_the_header_out() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        // The header is the board's row, and the search stands at its foot.
        XCTAssertFalse(ids.contains("cherry.header"))
        XCTAssertFalse(ids.contains("cherry.search"))
        let flex = try XCTUnwrap(
            ids.firstIndex(of: NSToolbarItem.Identifier.flexibleSpace.rawValue)
        )
        XCTAssertLessThan(flex, try XCTUnwrap(ids.firstIndex(of: "cherry.help")))
    }

    func test_the_pane_section_follows_the_system_separator() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        let help = try XCTUnwrap(ids.firstIndex(of: "cherry.help"))
        let separator = try XCTUnwrap(
            ids.firstIndex(of: "NSToolbarInspectorTrackingSeparatorItemIdentifier"),
            "the system's inspector tracking separator must be in the bar"
        )
        let toggle = try XCTUnwrap(ids.firstIndex(of: "cherry.paneToggle"))
        let close = try XCTUnwrap(ids.firstIndex(of: "cherry.paneClose"))
        // «?» (main area) → separator → toggle → close, the two together
        // at the window's corner (owner 2026-12-14).
        XCTAssertLessThan(help, separator)
        XCTAssertLessThan(separator, toggle)
        XCTAssertLessThan(toggle, close)
        // The pane's buttons are 36 × 36 glass capsules inside their padded
        // hosts (spaces repeat in the bar — base and section each have one —
        // so no unique-keyed map).
        let item = { (id: String) in toolbar.items.first { $0.itemIdentifier.rawValue == id } }
        for id in ["cherry.paneToggle", "cherry.paneClose"] {
            let host = try XCTUnwrap(item(id)?.view)
            let button = try XCTUnwrap(host.subviews.first)
            XCTAssertEqual(button.bounds.width, Layout.titlebarItemSize, accuracy: 2)
            XCTAssertEqual(button.bounds.height, Layout.titlebarItemSize, accuracy: 2)
        }
    }

    /// Owner rule 2026-12-13: the same 8 pt (`Layout.toolbarSpacing`)
    /// between any two neighbours in the bar and from an end button to the
    /// window's or pane's edge — the «?» lives in the same layout as the
    /// rest, no per-button insets.
    func test_the_right_toolbar_keeps_the_eight_point_rhythm() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let content = try XCTUnwrap(scene.window.contentView)

        func capsule(_ id: String) throws -> NSView {
            let host = try XCTUnwrap(
                toolbar.items.first { $0.itemIdentifier.rawValue == id }?.view
            )
            return try XCTUnwrap(host.subviews.first)
        }
        func frame(_ view: NSView) -> NSRect {
            view.convert(view.bounds, to: content)
        }

        let help = try capsule("cherry.help")
        let toggle = try capsule("cherry.paneToggle")
        let close = try capsule("cherry.paneClose")
        // The tracking separator stands at the divider — with the floating
        // inspector the pane is the second subview's leading edge.
        let divider = scene.split.splitView.arrangedSubviews[1].frame.minX
        let width = content.bounds.width
        let eight = Layout.toolbarSpacing

        // button ↔ button, button ↔ separator, end button ↔ window edge.
        XCTAssertEqual(abs(frame(help).maxX - divider), eight, accuracy: 1)
        // «В отдельном окне» stands right beside the close (owner 2026-12-14).
        XCTAssertEqual(frame(close).minX - frame(toggle).maxX, eight, accuracy: 0.5)
        XCTAssertEqual(abs(width - frame(close).maxX), eight, accuracy: 0.5)
        // One size for every capsule: 36 pt in the 52 pt strip — 8 pt above
        // and below on the bar's own centring.
        for view in [help, toggle, close] {
            XCTAssertEqual(view.bounds.height, Layout.titlebarItemSize, accuracy: 0.5)
        }
    }

    func test_the_pane_section_is_taken_off_when_the_pane_shuts() throws {
        // A launch with a shut pane has the base strip only; opening the
        // pane inserts its section (v1: «Hidden while it is shut»).
        let scene = makeScene(collapsed: true)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        var ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertFalse(ids.contains("cherry.paneToggle"))
        XCTAssertFalse(ids.contains("cherry.paneClose"))
        XCTAssertFalse(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))

        scene.split.toggleInspector(nil)
        _ = RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertTrue(ids.contains("cherry.paneToggle"))
        XCTAssertTrue(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))
    }
}

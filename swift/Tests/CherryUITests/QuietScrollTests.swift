import AppKit
import XCTest

@testable import CherryApp

/// Nothing on screen: the scroller is unseen until a scroll of the user's.
@MainActor
final class QuietScrollTests: XCTestCase {
    func test_the_scroller_is_unseen_until_a_scroll() throws {
        let scroll = QuietScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.flashScrollers()
        let bar = try XCTUnwrap(scroll.verticalScroller)
        XCTAssertEqual(bar.alphaValue, 0)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertEqual(bar.alphaValue, 1)
    }

    /// The window alone grows: the columns keep their size, so nothing tied to
    /// a change of size hears of it, and the system's own flash showed
    /// (owner 2026-12-24). No window is ever shown.
    func test_a_window_resize_leaves_every_column_scroller_unseen() throws {
        SharedBoardFixture.clearBoard()
        for n in 0..<40 { SharedBoardFixture.create("задача \(n)") }
        defer { SharedBoardFixture.clearBoard() }
        let board = BoardView(store: SharedBoardFixture.store)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: true
        )
        window.contentView = board
        board.layoutSubtreeIfNeeded()
        func scrolls(_ view: NSView) -> [QuietScrollView] {
            (view as? QuietScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        XCTAssertFalse(scrolls(board).isEmpty)
        // The user has scrolled every column once: it is after this that the
        // flash came back, and a board never scrolled does not show it.
        for scroll in scrolls(board) {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        for width in stride(from: CGFloat(910), through: 1100, by: 10) {
            window.setContentSize(NSSize(width: width, height: 600))
            board.layoutSubtreeIfNeeded()
            for scroll in scrolls(board) {
                scroll.scrollerStyle = .overlay
                scroll.tile()
                scroll.flashScrollers()
                if let bar = scroll.verticalScroller { XCTAssertEqual(bar.alphaValue, 0, "at \(width)") }
            }
        }
        XCTAssertFalse(window.isVisible)
    }
}


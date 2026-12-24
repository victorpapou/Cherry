import AppKit
import XCTest

@testable import YattApp

/// No window: a resize must not flash the scroller, a scroll brings it back.
@MainActor
final class QuietScrollTests: XCTestCase {
    func test_a_resize_hides_the_scroller_until_a_scroll() throws {
        let scroll = QuietScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.setFrameSize(NSSize(width: 300, height: 180))
        let bar = try XCTUnwrap(scroll.verticalScroller)
        XCTAssertEqual(bar.alphaValue, 0)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        XCTAssertEqual(bar.alphaValue, 1)
    }
}

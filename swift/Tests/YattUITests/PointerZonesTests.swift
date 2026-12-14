import XCTest
@testable import YattApp

@MainActor
final class PointerZonesTests: XCTestCase {
    /// The capsule over the columns keeps the arrow: the text under it asked
    /// for the I-beam and the two flickered.
    func test_the_timer_capsule_answers_with_the_arrow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let bar = TimerBar(frame: NSRect(x: 100, y: 20, width: 100, height: 40))
        window.contentView!.addSubview(text)
        window.contentView!.addSubview(bar)
        let zone = { NSCursor.zone(in: window, at: $0, flags: []) }
        XCTAssertEqual(zone(NSPoint(x: 101, y: 21)), .arrow)
        XCTAssertNil(zone(NSPoint(x: 20, y: 20)))
    }
}

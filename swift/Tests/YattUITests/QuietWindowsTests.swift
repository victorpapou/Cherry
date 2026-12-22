import AppKit
import XCTest
import YattTestQuiet

/// A test run must not flash windows over the owner's work.
@MainActor
final class QuietWindowsTests: XCTestCase {
    func testTestWindowsAreNotVisibleOnScreen() throws {
        try XCTSkipUnless(YattTestsAreQuiet(), "CHERRY_TESTS_ONSCREEN is set")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.ignoresMouseEvents)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber))
        let info = try XCTUnwrap((list as? [[String: Any]])?.first)
        XCTAssertEqual(info[kCGWindowAlpha as String] as? Double, 0, "the window server draws nothing")
    }
}

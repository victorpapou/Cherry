import AppKit
import XCTest
import YattTestQuiet

/// A test run must not show a window, take the keyboard or swap Spaces.
@MainActor
final class QuietWindowsTests: XCTestCase {
    func testTestWindowsNeverReachTheScreen() {
        XCTAssertTrue(YattTestsAreQuiet())
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 100),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.toggleFullScreen(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
    }
}

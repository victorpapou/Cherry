import AppKit
import XCTest

@testable import YattApp

@MainActor
final class TabPressTests: XCTestCase {
    /// A page just picked waits for its glass: a press there fell on bare
    /// views and dragged the window by the settings' tabs (owner 2026-12-22).
    func test_a_press_on_the_tab_whose_plate_is_still_riding_stays_the_tabs() throws {
        let tabs = SettingsTabs()
        tabs.frame = NSRect(x: 0, y: 0, width: tabs.fullWidth, height: SettingsTabs.height)
        let window = NSWindow(contentRect: tabs.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(tabs)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        tabs.layoutSubtreeIfNeeded()
        let last = try XCTUnwrap(SettingsModel.Page.allCases.last)
        tabs.select(last)
        let spot = tabs.openFrame
        XCTAssertFalse(tabs.pillFrame.contains(NSPoint(x: spot.midX, y: spot.midY)), "the plate has not ridden yet")
        func hit() -> NSView? {
            tabs.hitTest(tabs.convert(NSPoint(x: spot.midX, y: spot.midY), to: tabs.superview))
        }
        XCTAssertTrue(hit() is TabButton)
        XCTAssertFalse(try XCTUnwrap(hit()).mouseDownCanMoveWindow)
        // Landed, the glass takes the press itself.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        XCTAssertFalse(hit() is TabButton)
        XCTAssertFalse(try XCTUnwrap(hit()).mouseDownCanMoveWindow)
    }
}

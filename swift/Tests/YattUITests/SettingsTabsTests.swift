import AppKit
import XCTest

@testable import YattApp

/// The settings' tab row rides the space tabs' machinery on a fixed list
/// (owner 2026-12-17): the pill stands on the open page, and the row melts
/// at its edges only once it outgrows its room.
@MainActor
final class SettingsTabsTests: XCTestCase {
    private var window: NSWindow?
    private var strip: SettingsTabs?
    private var host: StripHost?

    override func tearDown() {
        window?.close()
        window = nil
        strip = nil
        host = nil
        super.tearDown()
    }

    func test_the_pill_stands_on_the_open_page_and_rides_to_the_next() {
        build(room: 400)
        guard let strip else { return XCTFail("no strip") }

        XCTAssertEqual(strip.pillFrame.minX, 0, accuracy: 0.5,
                       "at rest the pill lies on the first page")
        XCTAssertEqual(strip.pillFrame.width, Metrics.tab.width, accuracy: 0.5)

        strip.select(.pomodoro, animated: false)
        let next = Metrics.tab.width + SettingsTabs.gap
        XCTAssertEqual(strip.pillFrame.minX, next, accuracy: 0.5,
                       "told still, the pill lands on the second page at once")
        XCTAssertEqual(strip.openFrame.minX, next, accuracy: 0.5,
                       "the open page's own frame rides with it")

        strip.select(.look, animated: false)
        XCTAssertEqual(strip.pillFrame.minX, 2 * next, accuracy: 0.5)
    }

    func test_selecting_the_open_page_moves_nothing() {
        build(room: 400)
        guard let strip else { return XCTFail("no strip") }
        strip.select(.general)
        XCTAssertEqual(strip.pillFrame.minX, 0, accuracy: 0.5,
                       "the page already open takes no ride")
    }

    /// Three pages fit an ample room: the row takes no melt.
    func test_an_ample_room_takes_no_melt() {
        build(room: 400)
        guard let strip else { return XCTFail("no strip") }
        XCTAssertNil(strip.stripLayer?.mask, "a row within its room takes no melt")
    }

    /// Pages past the room: the row melts at both edges, as the spaces' row
    /// does (owner 2026-12-17: «только на краях»).
    func test_a_row_past_its_room_melts_at_the_edges() {
        build(room: 120)
        guard let strip else { return XCTFail("no strip") }
        XCTAssertNotNil(strip.stripLayer?.mask,
                        "a row outgrowing its room melts at the edges")
    }

    /// Over the open tab the glass must answer the press, whatever the hit
    /// lands on — the icon's hosting view, the name, the button itself
    /// (the spaces' own road, owner 2026-12-17).
    func test_a_press_anywhere_on_the_open_tab_reaches_the_glass() {
        build(room: 400)
        guard let strip else { return XCTFail("no strip") }

        // The first tab stands open: wherever the point lands on it, the
        // answer must be the glass, not one of the button's own views.
        let tab = NSRect(x: 0, y: 0, width: Metrics.tab.width, height: SettingsTabs.height)
        let iconCenter = NSPoint(x: tab.midX, y: SettingsTabs.iconTop + Metrics.iconSide / 2)
        let labelCenter = NSPoint(x: tab.midX, y: SettingsTabs.labelTop + 8)
        let through = [iconCenter, labelCenter, NSPoint(x: tab.midX, y: tab.midY)]
        for point in through {
            let hit = strip.hitTest(point)
            let inGlass = sequence(first: hit, next: { $0?.superview })
                .prefix(10).contains { $0 is TabPlate }
            XCTAssertNotNil(hit, "the glass answers the press at \(point)")
            XCTAssertTrue(inGlass, "the press lands in the glass, not on the tab, at \(point)")
        }

        // On another tab the button answers: its icon's hosting view and
        // its name must not eat the press, or the click would not pick.
        let otherX = Metrics.tab.width + SettingsTabs.gap
        for point in [iconCenter, labelCenter] {
            let hit = strip.hitTest(NSPoint(x: otherX + point.x, y: point.y))
            XCTAssertTrue(hit is TabButton, "another tab's own views take the click at \(point)")
        }
    }

    // MARK: - The harness

    private func build(room: CGFloat) {
        let made = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: room + 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        made.isReleasedWhenClosed = false
        let strip = SettingsTabs(frame: .zero)
        let host = StripHost(strip)
        made.contentView!.addSubview(host)
        host.frame = NSRect(
            x: 0, y: 0,
            width: min(strip.fullWidth + 2 * TabScroller.spill, room),
            height: SettingsTabs.height + 2 * TabScroller.spill
        )
        host.layoutSubtreeIfNeeded()
        window = made
        self.strip = strip
        self.host = host
    }
}

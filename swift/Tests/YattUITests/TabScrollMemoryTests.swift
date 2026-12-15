import AppKit
import XCTest

@testable import YattApp
@testable import YattFFIBindings

@MainActor
final class TabScrollMemoryTests: XCTestCase {
    private var window: NSWindow?
    private var tabs: SpaceTabs?
    private var scroller: TabScroller?

    override func tearDown() {
        window?.close()
        window = nil
        tabs = nil
        scroller = nil
        super.tearDown()
    }

    /// Five spaces in a narrow room: the hand scrolls to the last tab by
    /// real scroll events, the room grows wide and comes back narrow — the
    /// row must come home to where the hand left it, whatever the system
    /// shuffled in between (owner 2026-12-15).
    func test_resize_returnsTheRowToWhereTheHandLeftIt() {
        build(count: 5, room: 220)
        guard let tabs, let scroller else { return XCTFail("no row") }
        let spill = TabScroller.spill

        // The row overflows the narrow room.
        let end = max(-spill, tabs.frame.width - scroller.bounds.width + spill)
        XCTAssertGreaterThan(end, -spill, "five tabs must overflow the narrow room")

        // The hand scrolls to the last tab, by the gesture itself.
        flingToEnd()
        XCTAssertEqual(scroller.contentView.bounds.minX, end, accuracy: 0.5,
                       "the gesture must reach the row's end")

        // The room grows: the row fits. A stray hand finds nothing to move.
        scroller.room = 900
        layout()
        XCTAssertLessThanOrEqual(tabs.frame.width, scroller.bounds.width - 2 * spill, "the row must fit")
        flingToEnd()
        XCTAssertEqual(scroller.contentView.bounds.minX, -spill, accuracy: 0.5,
                       "a fitting row does not move, and forgets nothing")

        // The room shrinks again: the row comes home to the remembered end.
        scroller.room = 220
        layout()
        XCTAssertEqual(scroller.contentView.bounds.minX, end, accuracy: 0.5,
                       "the row must return to where the hand left it")
    }

    /// The one «+» rides the row's end when it fits, sticks at the melted
    /// edge while the row overflows, and reaches its own place exactly when
    /// the hand scrolls to the end (owner 2026-12-15).
    func test_onePlus_sticksAtTheMeltedEdgeAndReachesItsPlaceAtTheEnd() {
        build(count: 5, room: 220)
        guard let tabs, let scroller else { return XCTFail("no row") }
        let spill = TabScroller.spill

        // At the start of the scroll the «+» stands at the melted edge.
        let stuck = -spill + scroller.bounds.width - spill - SpaceTabs.height
        XCTAssertLessThan(stuck, tabs.addNaturalX, "the edge must sit before the «+»'s own place")
        XCTAssertEqual(tabs.plusX, stuck, accuracy: 0.5, "the «+» must stick at the edge")

        // At the end of the scroll it reaches its own place in the row.
        flingToEnd()
        XCTAssertEqual(scroller.contentView.bounds.minX,
                       max(-spill, tabs.frame.width - scroller.bounds.width + spill), accuracy: 0.5)
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5, "the «+» must ride free at the end")
    }

    /// The pill lying under the sticky «+» melts whole: the glass's mask
    /// takes the row's gradient laid against the pill's own place, not the
    /// row's origin — at the origin the pill reads only the opaque slice
    /// and never melts (owner 2026-12-15).
    func test_melt_liesOnTheGlassAtItsOwnPlace() {
        build(count: 5, room: 220)
        guard let tabs, let scroller else { return XCTFail("no row") }
        flingToEnd()
        guard let glass = tabs.plateLayer else { return XCTFail("no glass layer") }
        guard let mask = glass.mask else { return XCTFail("no melt on the glass") }
        XCTAssertEqual(mask.frame.minX, -tabs.plateX, accuracy: 0.5,
                       "the melt must sit where the glass stands in the row")
        XCTAssertEqual(mask.frame.width, tabs.frame.width, accuracy: 0.5,
                       "the melt must span the whole row, the pill melting wherever it lies")
        // And it follows the glass: the pill moved, the melt moved with it.
        scroller.room = 900
        layout()
        scroller.room = 220
        layout()
        guard let moved = glass.mask else { return XCTFail("melt lost after the room round") }
        XCTAssertEqual(moved.frame.minX, -tabs.plateX, accuracy: 0.5)
    }

    // MARK: - The harness

    /// A horizontal hand, one wheel tick at a time, until the row will not
    /// move: the same road a trackpad's swipe takes. The scroll view lets a
    /// wheel in only while its window is key and it is the first responder,
    /// and the elastic end needs a breath to settle back (owner 2026-12-15).
    private func flingToEnd() {
        guard let scroller else { return }
        for _ in 0..<60 {
            let was = scroller.contentView.bounds.minX
            tick(delta: -30)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if abs(scroller.contentView.bounds.minX - was) < 0.5 { break }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }

    private func tick(delta: Int) {
        guard let cg = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0
        ) else { return }
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(delta))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(delta))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        guard let event = NSEvent(cgEvent: cg) else { return }
        scroller?.scrollWheel(with: event)
    }

    private func build(count: Int, room: CGFloat) {
        let made = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 700, height: 60),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        made.isReleasedWhenClosed = false
        let row = SpaceTabs(frame: .zero)
        let scroll = TabScroller(row)
        made.contentView!.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: made.contentView!.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: made.contentView!.topAnchor),
        ])
        let spaces = (0..<count).map { index in
            SpaceInfo(id: "s\(index)", name: "Space \(index)", columns: [], tracked: nil, color: 0)
        }
        row.show(spaces, current: "s0")
        scroll.room = room
        window = made
        tabs = row
        scroller = scroll
        layout()
        made.orderFront(nil)
        // The scroll view lets a wheel in only while the window is key and
        // the scroller is its first responder (owner 2026-12-15).
        made.makeKeyAndOrderFront(nil)
        made.makeFirstResponder(scroll)
        // The window must come alive before a wheel tick will move it.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private func layout() {
        window?.contentView?.layoutSubtreeIfNeeded()
    }
}

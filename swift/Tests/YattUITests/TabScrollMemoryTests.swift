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

    /// Five spaces in a narrow room: the row overflows, its «+» sticks at
    /// the melted edge, and a wide–narrow round of the room brings the row
    /// home to where the hand left it (owner 2026-12-15).
    func test_resize_returnsTheRowToWhereTheHandLeftIt() {
        build(count: 5, room: 220)
        guard let tabs, let scroller else { return XCTFail("no row") }
        let spill = TabScroller.spill

        // The row overflows the narrow room.
        let end = max(-spill, tabs.frame.width - scroller.bounds.width + spill)
        XCTAssertGreaterThan(end, -spill, "five tabs must overflow the narrow room")

        // The hand scrolls to the last tab.
        scroller.contentView.scroll(to: NSPoint(x: end, y: -spill))
        scroller.reflectScrolledClipView(scroller.contentView)
        XCTAssertEqual(scroller.contentView.bounds.minX, end, accuracy: 0.5)

        // The room grows: the row fits, the «+» rides back to the row's end.
        scroller.room = 900
        layout()
        XCTAssertLessThanOrEqual(tabs.frame.width, scroller.bounds.width - 2 * spill, "the row must fit")
        XCTAssertEqual(tabs.addNaturalX, tabs.fullWidth - SpaceTabs.height, accuracy: 0.5)
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5, "the «+» rides the row's end")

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
        let end = max(-spill, tabs.frame.width - scroller.bounds.width + spill)
        scroller.contentView.scroll(to: NSPoint(x: end, y: -spill))
        scroller.reflectScrolledClipView(scroller.contentView)
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5, "the «+» must ride free at the end")
    }

    // MARK: - The harness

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
    }

    private func layout() {
        window?.contentView?.layoutSubtreeIfNeeded()
    }
}

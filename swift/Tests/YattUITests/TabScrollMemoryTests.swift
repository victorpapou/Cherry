import AppKit
import XCTest

@testable import YattApp
@testable import YattFFIBindings
import YattUI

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

    /// The melt lives on the strip's own layer only; the glass beside it
    /// never takes a mask (an ancestor mask breaks its Liquid Glass
    /// backdrop). The «+» stands above the strip, past the mask, and never
    /// melts (owner 2026-12-16).
    func test_meltStaysOnTheStripAndNeverMasksTheGlass() {
        build(count: 5, room: 220, current: "s4")
        guard let tabs, let scroller else { return XCTFail("no row") }
        // At rest at the start of an overflowing row the tail lies past the
        // right edge: the strip melts there, the «+» stands whole above it.
        scroller.contentView.scroll(to: NSPoint(x: -TabScroller.spill, y: -TabScroller.spill))
        scroller.layoutSubtreeIfNeeded()
        let mask = try! XCTUnwrap(tabs.stripLayer?.mask, "the strip must wear the melt")
        XCTAssertLessThan(opacityAt(mask, tabs.addNaturalX + 15), 0.5,
                          "the strip must melt past the right edge")
        XCTAssertNil(tabs.glassLayer?.mask, "the glass must never wear the melt mask")
        XCTAssertEqual(tabs.plusX, -TabScroller.spill + scroller.bounds.width - TabScroller.spill - SpaceTabs.height,
                       accuracy: 0.5, "the «+» sticks at the melted edge")
        // Scrolled to the end, the «+» rides free at the row's end; the
        // head, scrolled out of the road, melts at the left edge with the
        // row, while the open tab rides whole in the middle of the road.
        flingToEnd()
        let endMask = try! XCTUnwrap(tabs.stripLayer?.mask, "the strip must wear the melt")
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5,
                       "at rest at the end the «+» rides free")
        let minX = scroller.contentView.bounds.minX
        XCTAssertLessThan(opacityAt(endMask, minX + 1), 0.5,
                          "the head past the edge melts with the strip")
        XCTAssertEqual(opacityAt(endMask, tabs.pillX), 1, accuracy: 0.01,
                       "the strip inside the road stays whole")
        XCTAssertNil(tabs.glassLayer?.mask, "the glass keeps no mask at the end either")
    }

    /// The open tab's press must reach the glass under it, or the glass
    /// never answers the hand (owner 2026-12-17: «стекло не активное»).
    func test_openTabsButtonDoesNotStealThePressFromTheGlass() {
        build(count: 3, room: 900)
        guard let tabs, let parent = tabs.superview else { return XCTFail("no row") }
        let point = tabs.convert(NSPoint(x: tabs.pillX, y: tabs.bounds.midY), to: parent)
        let hit = tabs.hitTest(point)
        XCTAssertNotNil(hit)
        XCTAssertFalse(hit is NSButton, "the press must go to the glass, not the tab's button")
    }

    /// While the open tab is held, its face is inside the glass and swells
    /// with it; let go, it returns to its button (owner 2026-12-17: «контент
    /// будто над табой»).
    func test_heldOpenTabsFaceSwellsInsideTheGlass() throws {
        build(count: 3, room: 900)
        guard let tabs, let parent = tabs.superview, let window else { return XCTFail("no row") }
        let point = NSPoint(x: tabs.pillX, y: tabs.bounds.midY)
        let glass = try XCTUnwrap(tabs.hitTest(tabs.convert(point, to: parent)))
        let face = try XCTUnwrap(faces(in: tabs).first { face in
            face.superview.map { $0.convert($0.bounds, to: tabs).contains(point) } ?? false
        })
        XCTAssertTrue(face.superview is NSButton)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: tabs.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        glass.mouseDown(with: try event(.leftMouseDown))
        XCTAssertFalse(face.superview is NSButton, "the held face must be inside the glass")
        glass.mouseUp(with: try event(.leftMouseUp))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(face.superview is NSButton, "let go, the face returns to its button")
    }

    private func faces(in view: NSView) -> [TabFace] {
        view.subviews.flatMap { ($0 as? TabFace).map { [$0] } ?? faces(in: $0) }
    }

    /// The mask's own opacity at a point of the row, from its gradient
    /// stops (black = opaque, clear = melted).
    private func opacityAt(_ mask: CALayer?, _ x: CGFloat) -> CGFloat {
        guard let gradient = mask as? CAGradientLayer,
              let colors = gradient.colors as? [CGColor],
              let locations = gradient.locations as? [CGFloat] else { return 1 }
        let lo = gradient.frame.minX, hi = gradient.frame.maxX
        guard hi > lo else { return 1 }
        let t = (x - lo) / (hi - lo)
        guard t >= 0, t <= 1, let first = colors.first else { return 1 }
        var lastLocation: CGFloat = 0, lastAlpha = first.alpha
        for (color, location) in zip(colors, locations) {
            let alpha = color.alpha
            if t <= location {
                let span = location - lastLocation
                if span <= 0 { return alpha }
                let k = (t - lastLocation) / span
                return lastAlpha + (alpha - lastAlpha) * k
            }
            lastLocation = location; lastAlpha = alpha
        }
        return lastAlpha
    }

    /// Pulled past the end (the rubber band puts the clip beyond the rest
    /// clamp), the «+» is released the moment its own place comes back
    /// inside the edge and rides back with the row; the row unravels from
    /// its own end while the head melts at the left edge (owner
    /// 2026-12-16).
    func test_band_releasesThePlusToTheRowAndKeepsItWhole() {
        build(count: 5, room: 220)
        guard let tabs, let scroller else { return XCTFail("no row") }
        flingToEnd()
        let spill = TabScroller.spill

        // The hand pulls 40 points past the end.
        var origin = scroller.contentView.bounds.origin
        origin.x += 40
        scroller.contentView.scroll(to: origin)
        scroller.layoutSubtreeIfNeeded()

        let minX = scroller.contentView.bounds.minX
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5,
                       "pulled past the end, the «+» rides back with the row's end")
        guard let mask = tabs.stripLayer?.mask else { return XCTFail("no melt on the strip") }
        XCTAssertEqual(mask.frame.maxX, tabs.frame.width + SpaceTabs.height, accuracy: 0.5,
                       "the mask keeps inside the row's own end (it outlies the strip)")
        // Over the limit the row stays whole (owner 2026-12-17): no mask
        // eats into the banded end, it pulls away with air.
        XCTAssertGreaterThan(opacityAt(mask, tabs.plusX + 15), 0.5,
                             "pulled past the end, the strip stays whole under the released «+»")
        // The glass stands beside the strip and keeps its own layer free.
        XCTAssertNil(tabs.glassLayer?.mask, "pulled past the end, the glass takes no mask")

        // And back at rest the «+» comes home to the row's end. The open
        // tab sits at the row's head, cut by the window's left edge, and
        // melts there with the row while the glass keeps whole.
        origin.x -= 40
        scroller.contentView.scroll(to: origin)
        scroller.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.plusX, tabs.addNaturalX, accuracy: 0.5,
                       "back at rest, the «+» rides free at the row's end")
        let restMask = try! XCTUnwrap(tabs.stripLayer?.mask, "the strip must wear the melt")
        XCTAssertLessThan(opacityAt(restMask, tabs.pillX), 0.5,
                          "the strip at the cut edge keeps its melt geometry")
        XCTAssertNil(tabs.glassLayer?.mask, "the glass at rest still takes no mask")
    }

    // MARK: - The drop ring (owner 2026-12-17)

    /// «Акцент в цвет спейса» on: the ring takes the hovered space's own
    /// colour — grey for a space without one. Off: the ring, like everything,
    /// takes the settings accent.
    func test_the_drop_ring_follows_the_hovered_space() {
        build(count: 3, room: 700)
        guard let tabs else { return XCTFail("no row") }
        defer { UserDefaults.standard.removeObject(forKey: SpaceAccent.key) }
        // build() makes three grey spaces; give them colours.
        let recolored = [
            SpaceInfo(id: "s0", name: "Space 0", columns: [], tracked: nil, color: 0),
            SpaceInfo(id: "s1", name: "Space 1", columns: [], tracked: nil, color: 4),
            SpaceInfo(id: "s2", name: "Space 2", columns: [], tracked: nil, color: 1),
        ]
        tabs.show(recolored, current: "s0")

        // The toggle off: the settings accent paints everything, ring too.
        UserDefaults.standard.set(false, forKey: SpaceAccent.key)
        tabs.highlight("s1")
        for id in ["s0", "s1", "s2"] {
            XCTAssertEqual(tabs.ringColor(for: id), Palette.accent)
        }

        // The toggle on: the hovered space's own colour.
        UserDefaults.standard.set(true, forKey: SpaceAccent.key)
        XCTAssertEqual(tabs.ringColor(for: "s1"), NSColor.systemRed)
        XCTAssertEqual(tabs.ringColor(for: "s2"), NSColor.systemBlue)
        XCTAssertEqual(tabs.ringColor(for: "s0"), NSColor.systemGray)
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

    func build(count: Int, room: CGFloat, current: String = "s0") {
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
        row.show(spaces, current: current)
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

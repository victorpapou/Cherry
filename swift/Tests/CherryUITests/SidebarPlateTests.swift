import AppKit
import XCTest

@testable import CherryApp
@testable import CherryUI

/// Nothing on screen: the sidebar's glass rides out of the archive to a space
/// (owner 2026-12-24: it jumped there, and dimmed the names it passed).
@MainActor
final class SidebarPlateTests: XCTestCase {
    func test_the_plate_rides_from_the_archive_to_a_space_every_time() throws {
        let store = SharedBoardFixture.store
        let first = store.currentSpace
        try store.createSpace(name: "Личное")
        let second = store.currentSpace
        defer {
            store.selectSpace(first)
            try? store.deleteSpace(second)
        }
        let list = SidebarViewController(store: store)
        let header = SpaceTabs()
        header.show(store.spaces, current: first)
        list.tabs = header
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.contentView = list.view
        list.view.layoutSubtreeIfNeeded()
        // As the window wires them: the archive's page, and leaving it.
        list.onArchive = { list.archiveShown = true }
        list.onSpace = { id in
            list.archiveShown = false
            store.selectSpace(id)
            // What the window does on `spaceChanged`.
            list.reload()
        }

        func find<T: NSView>(_ view: NSView, _: T.Type) -> T? {
            if let found = view as? T { return found }
            return view.subviews.lazy.compactMap { find($0, T.self) }.first
        }
        let strip = try XCTUnwrap(find(list.view, SpaceTabs.self))
        let plate = try XCTUnwrap(find(strip, TabPlate.self))
        let buttons = try XCTUnwrap(find(strip, StripView.self)).subviews.compactMap { $0 as? TabButton }
            .sorted { $0.tag < $1.tag }
        XCTAssertEqual(buttons.count, store.spaces.count + 2, "the archive, the spaces, «New space»")
        let firstRow = 1 + (store.spaces.firstIndex { $0.id == first } ?? 0)
        let secondRow = 1 + (store.spaces.firstIndex { $0.id == second } ?? 0)
        func pick(_ row: Int) {
            buttons[row].sendAction(buttons[row].action, to: buttons[row].target)
            strip.layoutSubtreeIfNeeded()
        }
        // The open space and the other one by turns, clicks close together.
        for row in [firstRow, secondRow, firstRow, secondRow] {
            pick(0)
            Glide.stop(plate, "y")
            plate.frame.origin.y = buttons[0].frame.minY
            let from = plate.frame.minY
            pick(row)
            XCTAssertTrue(Glide.isMovingY(plate), "row \(row)")
            XCTAssertEqual(plate.frame.minY, from, accuracy: 0.5, "row \(row) starts where it was seen")
        }
        // A space changed by a key or a menu, not by a click in the list.
        Glide.stop(plate, "y")
        plate.frame.origin.y = buttons[secondRow].frame.minY
        store.selectSpace(first)
        list.reload()
        XCTAssertTrue(Glide.isMovingY(plate), "the plate rides, not jumps")
        XCTAssertEqual(buttons[1].frame.minY, 67, "the first space stands where its row stood")
        XCTAssertFalse(window.isVisible)
    }
}

/// The system's glass grows only what lies inside it (owner 2026-12-24: the
/// sidebar's row stayed still under the hand).
@MainActor
final class SidebarPressTests: XCTestCase {
    func test_a_held_row_of_the_list_stands_inside_the_glass() throws {
        let store = SharedBoardFixture.store
        let first = store.currentSpace
        var made: [String] = []
        for name in ["Два", "Три"] {
            try store.createSpace(name: name)
            made.append(store.currentSpace)
        }
        defer {
            store.selectSpace(first)
            made.forEach { try? store.deleteSpace($0) }
        }
        let list = SidebarViewController(store: store)
        let header = SpaceTabs()
        header.show(store.spaces, current: store.currentSpace)
        list.tabs = header
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.contentView = list.view

        func find<T: NSView>(_ view: NSView, _: T.Type) -> T? {
            if let found = view as? T { return found }
            return view.subviews.lazy.compactMap { find($0, T.self) }.first
        }
        // The first space, the third, the archive.
        for row in [1, 3, 0] {
            list.archiveShown = row == 0
            if row > 0 { store.selectSpace(store.spaces[row - 1].id) }
            list.reload()
            list.view.layoutSubtreeIfNeeded()
            let strip = try XCTUnwrap(find(list.view, SpaceTabs.self))
            let plate = try XCTUnwrap(find(strip, TabPlate.self))
            Glide.stop(plate, "y")
            let button = try XCTUnwrap(
                find(strip, StripView.self)?.subviews.compactMap { $0 as? TabButton }.first { $0.tag == row }
            )
            plate.frame = button.frame
            plate.layoutSubtreeIfNeeded()
            let face = try XCTUnwrap(find(button, TabFace.self))
            // The sign, the name and the bare end of the row all reach the glass.
            for x in [14, 50, button.frame.width - 40] {
                let point = strip.convert(NSPoint(x: x, y: button.frame.midY), to: list.view.superview)
                let hit = try XCTUnwrap(list.view.hitTest(point), "row \(row) x \(x)")
                XCTAssertTrue(hit.isDescendant(of: plate), "row \(row) x \(x): \(type(of: hit))")
            }
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: strip.convert(NSPoint(x: 50, y: button.frame.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
            plate.onPress?(event)
            list.reload()
            list.view.layoutSubtreeIfNeeded()
            XCTAssertTrue(plate.hosted === face, "row \(row)")
            XCTAssertTrue(face.isDescendant(of: plate), "row \(row)")
            XCTAssertNil(find(button, TabFace.self), "no copy left in row \(row)")
            XCTAssertEqual(face.frame, plate.bounds, "row \(row)")
            plate.onRelease?(event)
        }
        XCTAssertFalse(window.isVisible)
    }
}

/// A landing's own timer threw the face out of the glass from under a held
/// tab (owner 2026-12-24, his recording).
@MainActor
final class TabHoldTests: XCTestCase {
    func test_the_face_stays_in_the_glass_while_held_after_a_carry() throws {
        let store = SharedBoardFixture.store
        let first = store.currentSpace
        try store.createSpace(name: "Держать")
        let second = store.currentSpace
        store.selectSpace(first)
        defer {
            store.selectSpace(first)
            try? store.deleteSpace(second)
        }
        let header = SpaceTabs()
        header.show(store.spaces, current: first)
        let down = SpaceTabs(vertical: true, mirroring: header)
        for strip in [header, down] {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled], backing: .buffered, defer: true
            )
            strip.frame = NSRect(x: 0, y: 0, width: 300, height: strip === down ? 250 : 30)
            window.contentView?.addSubview(strip)
            strip.show(store.spaces, current: first)
            strip.layoutSubtreeIfNeeded()
            func find<T: NSView>(_ view: NSView, _: T.Type) -> T? {
                if let found = view as? T { return found }
                return view.subviews.lazy.compactMap { find($0, T.self) }.first
            }
            let plate = try XCTUnwrap(find(strip, TabPlate.self))
            let open = strip.openFrame
            let button = try XCTUnwrap(
                find(strip, StripView.self)?.subviews.compactMap { $0 as? TabButton }.first { $0.isCurrent }
            )
            let face = try XCTUnwrap(find(button, TabFace.self))
            func event(_ type: NSEvent.EventType, _ by: CGFloat) throws -> NSEvent {
                var at = NSPoint(x: open.midX, y: open.midY)
                if strip === down { at.y += by } else { at.x += by }
                return try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: strip.convert(at, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            func wait(_ time: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }
            func held(_ note: String) {
                XCTAssertTrue(plate.hosted === face, note)
                XCTAssertTrue(face.isDescendant(of: plate), note)
            }
            // Carried a little, let go, pressed again before it has landed.
            plate.onPress?(try event(.leftMouseDown, 0))
            plate.onDrag?(try event(.leftMouseDragged, 8))
            plate.onRelease?(try event(.leftMouseUp, 8))
            wait(TabCarry.landing - 0.1)
            plate.onPress?(try event(.leftMouseDown, 0))
            for tick in 0..<12 {
                wait(0.1)
                strip.needsLayout = true
                strip.layoutSubtreeIfNeeded()
                held("held \(tick)")
            }
            plate.onRelease?(try event(.leftMouseUp, 0))
            held("just let go")
            wait(TabCarry.landing)
            XCTAssertNil(plate.hosted)
            XCTAssertTrue(face.superview === button, "home again")
            XCTAssertFalse(strip.isCarrying, "the carry is tidied up too")
            XCTAssertFalse(window.isVisible)
            strip.removeFromSuperview()
        }
    }
}

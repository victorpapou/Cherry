import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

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

import AppKit
import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class PickTests: XCTestCase {
    func test_a_pick_spans_columns() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        BlockPick.ids = []
        defer { SharedBoardFixture.clearBoard(); BlockPick.ids = [] }
        let store = SharedBoardFixture.store
        for title in ["a", "b", "c"] { SharedBoardFixture.create(title, in: .inProgress) }
        SharedBoardFixture.create("d", in: .backlog)
        let one = ColumnTextView(column: .inProgress, store: store)
        let two = ColumnTextView(column: .backlog, store: store)
        for editor in [one, two] {
            editor.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
            editor.apply(rows: store.snapshot(editor.column))
            editor.peers = { [one, two] }
        }
        one.togglePick(0)
        one.togglePick(2)
        two.togglePick(0)
        XCTAssertEqual(two.allRoots.map(\.title).sorted(), ["a", "c", "d"])
        XCTAssertTrue(one.picksRows)
        one.togglePick(2)
        XCTAssertEqual(one.allRoots.map(\.title).sorted(), ["a", "d"])
        one.deletePicked()
        XCTAssertEqual(store.snapshot(.inProgress).map(\.title), ["b", "c"])
        XCTAssertEqual(store.snapshot(.backlog).map(\.title), [])
        XCTAssertTrue(BlockPick.ids.isEmpty)
    }

    func test_pictures_shake_only_when_the_whole_task_is_selected() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        let store = SharedBoardFixture.store
        for title in ["first", "second"] { SharedBoardFixture.create(title, in: .inProgress) }
        let editor = ColumnTextView(column: .inProgress, store: store)
        editor.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        editor.apply(rows: store.snapshot(.inProgress))
        let first = try XCTUnwrap(editor.titleRange(0))
        let row = try XCTUnwrap((0..<3).first { p in
            editor.setSelectedRange(first)
            return editor.paragraphIsWhollySelected(p)
        })
        editor.setSelectedRange(NSRange(location: first.location + 1, length: 2))
        XCTAssertFalse(editor.paragraphIsWhollySelected(row), "a piece of the text shakes the pictures")
        editor.setSelectedRange(NSRange(location: first.location, length: first.length + 4))
        XCTAssertTrue(editor.paragraphIsWhollySelected(row))
        XCTAssertFalse(editor.paragraphIsWhollySelected(row + 1))
    }

    func test_a_video_on_the_board_wears_glass() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("clip", in: .inProgress)
        let film = FileManager.default.temporaryDirectory.appendingPathComponent("glass-\(UUID().uuidString).mp4")
        try Data([0]).write(to: film)
        defer { try? FileManager.default.removeItem(at: film) }
        let id = try XCTUnwrap(store.snapshot(.inProgress).first).id
        try store.dispatch([.addImage(id: id, path: film.path)])
        let editor = ColumnTextView(column: .inProgress, store: store)
        editor.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        editor.apply(rows: store.snapshot(.inProgress))
        editor.layoutSubtreeIfNeeded()
        func glass(_ view: NSView) -> [NSGlassEffectView] {
            (view as? NSGlassEffectView).map { [$0] } ?? view.subviews.flatMap(glass)
        }
        editor.placeGlass()
        XCTAssertEqual(glass(editor).count, 1)
        XCTAssertEqual(glass(editor).first?.frame.width, 20)
        editor.rendersAll = true
        // A hidden glass is still drawn into a capture, it has to be out.
        XCTAssertTrue(glass(editor).isEmpty, "a blank disc lands in a drag's picture")
        editor.rendersAll = false
        XCTAssertEqual(glass(editor).count, 1)
        editor.hoverPicture(store.snapshot(.inProgress)[0].images[0])
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
        editor.placeGlass()
        XCTAssertEqual(glass(editor).first?.layer?.transform.m11 ?? 0, 1.05, accuracy: 0.001, "the disc stays small on a lifted card")
        editor.apply(rows: [])
        editor.placeGlass()
        XCTAssertTrue(glass(editor).isEmpty, "glass stays after its video is gone")
    }
}

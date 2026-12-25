import AppKit
import XCTest
import YattFFIBindings
@testable import CherryApp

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
}

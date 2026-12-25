import XCTest
import YattFFIBindings

@testable import CherryApp

/// Adding columns, down to the board's views (owner 2026-12-13).
@MainActor
final class ColumnAddTests: XCTestCase {
    func test_added_columns_appear_take_tasks_and_go() throws {
        let store = SharedBoardFixture.store
        let board = BoardView(store: store)
        let before = store.columns.map(\.id)
        for name in ["Идеи", "Идеи", "Потом"] {
            try store.addColumn(name: name)
        }
        let added = store.columns.map(\.id).filter { !before.contains($0) }
        XCTAssertEqual(added.count, 3, "same names are two columns")
        XCTAssertEqual(store.columns.suffix(3).map(\.name), ["Идеи", "Идеи", "Потом"])
        SharedBoardFixture.create("в новой", in: added[0])
        XCTAssertEqual(store.snapshot(added[0]).map(\.title), ["в новой"])
        try store.deleteColumn(added[0], moveTo: added[1])
        XCTAssertEqual(store.snapshot(added[1]).map(\.title), ["в новой"])
        try store.dispatch([.delete(ids: store.snapshot(added[1]).map(\.id))])
        try store.deleteColumn(added[1], moveTo: nil)
        try store.deleteColumn(added[2], moveTo: nil)
        XCTAssertEqual(store.columns.map(\.id), before)
        _ = board
    }
}

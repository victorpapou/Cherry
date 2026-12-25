import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp

/// What a drop sends: any row under any parent, as one undo step.
@MainActor
final class NestDropTests: XCTestCase {
    private func titles(_ store: BoardStore, _ column: ColumnId) -> [String] {
        store.snapshot(column).map { "\($0.title):\($0.depth)" }
    }

    func test_placeNestsAndPullsOutAndUndoes() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        for title in ["b", "a"] {
            try store.dispatch([.create(column: .inProgress, after: nil, parent: nil, title: title)])
        }
        func id(_ title: String) -> String { store.snapshot(.inProgress).first { $0.title == title }!.id }
        try store.dispatch([.create(column: .inProgress, after: nil, parent: id("b"), title: "b1")])
        let before = titles(store, .inProgress)
        XCTAssertEqual(before, ["a:0", "b:0", "b1:1"])

        try store.dispatch([.place(id: id("b"), to: .inProgress, parent: id("a"), before: nil)])
        XCTAssertEqual(titles(store, .inProgress), ["a:0", "b:1", "b1:2"])
        try store.dispatch([.undo])
        XCTAssertEqual(titles(store, .inProgress), before)

        // The subtask alone, out to another column.
        try store.dispatch([.place(id: id("b1"), to: .backlog, parent: nil, before: nil)])
        XCTAssertEqual(titles(store, .inProgress), ["a:0", "b:0"])
        XCTAssertEqual(titles(store, .backlog), ["b1:0"])
        try store.dispatch([.undo])
        XCTAssertEqual(titles(store, .inProgress), before)
        XCTAssertEqual(titles(store, .backlog), [])
    }
}

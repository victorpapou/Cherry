import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// What a sideways drop sends: the move and its depth as one undo step.
@MainActor
final class NestDropTests: XCTestCase {
    private func titles(_ store: BoardStore, _ column: ColumnId) -> [String] {
        store.snapshot(column).map { "\($0.title):\($0.depth)" }
    }

    func test_placeThenIndentNestsAndUndoesAtOnce() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        for title in ["b", "a"] {
            try store.dispatch([.create(column: .inProgress, after: nil, parent: nil, title: title)])
        }
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "c")])
        let a = store.snapshot(.inProgress).first { $0.title == "a" }!.id
        try store.dispatch([.create(column: .inProgress, after: nil, parent: a, title: "a1")])
        let before = titles(store, .inProgress)
        XCTAssertEqual(before, ["a:0", "a1:1", "b:0"])
        let c = store.snapshot(.backlog)[0].id
        let b = store.snapshot(.inProgress).first { $0.title == "b" }!.id

        // Across columns, two levels down: under a's last subtask.
        try store.dispatch([.place(ids: [c], to: .inProgress, before: b, depth: 2)])
        XCTAssertEqual(titles(store, .inProgress), ["a:0", "a1:1", "c:2", "b:0"])
        XCTAssertEqual(titles(store, .backlog), [])

        try store.dispatch([.undo])
        XCTAssertEqual(titles(store, .inProgress), before)
        XCTAssertEqual(titles(store, .backlog), ["c:0"])
    }
}

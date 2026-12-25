import AppKit
import XCTest
import YattFFIBindings
@testable import CherryApp

@MainActor
final class DuplicateTests: XCTestCase {
    func test_duplicate_puts_the_copy_below_with_subtasks() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("a", in: .inProgress)
        let a = store.snapshot(.inProgress)[0]
        SharedBoardFixture.create("b", in: .inProgress)
        try store.dispatch([.create(column: .inProgress, after: nil, parent: a.id, title: "x")])
        let rows = store.snapshot(.inProgress)
        let first = rows.first { $0.title == "a" }!
        try BlockClipboard.put([first.taskId], moving: false, after: first, in: .inProgress, store: store)
        let after = store.snapshot(.inProgress)
        let at = after.firstIndex { $0.taskId == first.taskId }!
        XCTAssertEqual(after[at..<at + 4].map(\.title), ["a", "x", "a", "x"])
        XCTAssertEqual(after.count, 5)
    }
}

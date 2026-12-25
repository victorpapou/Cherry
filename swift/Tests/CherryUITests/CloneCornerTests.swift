import AppKit
import XCTest
import YattFFIBindings
@testable import CherryApp

@MainActor
final class CloneCornerTests: XCTestCase {
    private var store: BoardStore { SharedBoardFixture.store }

    override func setUp() async throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
    }

    override func tearDown() async throws { SharedBoardFixture.clearBoard() }

    private func rows(_ column: ColumnId = .inProgress) -> [String] {
        store.snapshot(column).map { "\(String(repeating: "-", count: Int($0.depth)))\($0.title)\($0.done ? "+" : "")" }
    }

    /// a(x(y)), b
    private func seed() throws {
        SharedBoardFixture.create("a", in: .inProgress)
        let a = store.snapshot(.inProgress)[0]
        try store.dispatch([.create(column: .inProgress, after: nil, parent: a.id, title: "x")])
        let x = store.snapshot(.inProgress).first { $0.title == "x" }!
        try store.dispatch([.create(column: .inProgress, after: nil, parent: x.id, title: "y")])
        try store.dispatch([.create(column: .inProgress, after: a.id, parent: nil, title: "b")])
    }

    private func row(_ title: String) -> TaskRow { store.snapshot(.inProgress).first { $0.title == title }! }

    private func put(_ titles: [String], after: String?, in column: ColumnId = .inProgress) throws {
        try BlockClipboard.put(
            titles.map { row($0).taskId }, moving: false, after: after.map { row($0) }, in: column, store: store
        )
    }

    func test_copy_of_a_subtask_stays_beside_it() throws {
        try seed()
        try put(["x"], after: "x")
        XCTAssertEqual(rows(), ["a", "-x", "--y", "-x", "--y", "b"])
    }

    func test_copy_of_the_last_task_and_of_two() throws {
        try seed()
        try put(["a", "b"], after: "b")
        XCTAssertEqual(rows(), ["a", "-x", "--y", "b", "a", "-x", "--y", "b"])
        XCTAssertEqual(Set(store.snapshot(.inProgress).map(\.taskId)).count, 8)
    }

    func test_copy_to_another_column_keeps_ticks_and_leaves_the_original() throws {
        try seed()
        try store.dispatch([.toggle(id: row("y").id)])
        let before = rows()
        try put(["a"], after: nil, in: ColumnId.all.first { $0 != .inProgress }!)
        XCTAssertEqual(rows(), before)
        XCTAssertEqual(rows(ColumnId.all.first { $0 != .inProgress }!), before.filter { $0 != "b" })
    }

    func test_one_undo_takes_back_the_copies() throws {
        try seed()
        let before = rows()
        try put(["a", "b"], after: "b")
        try store.dispatch([.undo])
        XCTAssertEqual(rows(), before)
    }

    func test_a_copy_into_its_own_subtree() throws {
        try seed()
        try put(["a"], after: "y")
        XCTAssertEqual(rows(), ["a", "-x", "--y", "--a", "---x", "----y", "b"])
    }
}

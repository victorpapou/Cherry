import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp

/// Owner 2026-12-13: a whole title selected, or Esc, takes the task as a block.
@MainActor
final class BlockTests: XCTestCase {
    override func setUp() { Clipboard.board = NSPasteboard(name: .init("cherry.tests")) }

    private var store: BoardStore { SharedBoardFixture.store }

    private func editor(_ column: ColumnId) -> ColumnTextView {
        let editor = ColumnTextView(column: column, store: store)
        editor.updateSize(width: 300, viewportHeight: 500)
        editor.apply(rows: editor.fetchRows())
        return editor
    }

    private func titles(_ column: ColumnId) -> [String] { store.snapshot(column).map(\.title) }

    private func setUpParentAndTwo() throws {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("a", in: .inProgress)
        SharedBoardFixture.create("b", in: .inProgress)
        try store.dispatch([.create(column: .inProgress, after: nil, parent: store.snapshot(.inProgress)[0].id, title: "sub")])
    }

    func test_copy_and_paste_make_a_second_block_and_cut_moves_it() throws {
        defer { SharedBoardFixture.clearBoard() }
        try setUpParentAndTwo()
        let here = editor(.inProgress)
        here.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertTrue(here.picksRows)
        here.copy(nil)
        XCTAssertEqual(Clipboard.board.string(forType: .string), "- [ ] a\n  - [ ] sub")
        here.paste(nil)
        XCTAssertEqual(titles(.inProgress), ["a", "sub", "a", "sub", "b"])
        XCTAssertEqual(Set(store.snapshot(.inProgress).map(\.taskId)).count, 5)
        try store.dispatch([.undo])
        XCTAssertEqual(titles(.inProgress), ["a", "sub", "b"])

        here.apply(rows: here.fetchRows())
        here.setSelectedRange(NSRange(location: 0, length: 1))
        here.cut(nil)
        XCTAssertEqual(titles(.inProgress), ["a", "sub", "b"])
        let there = editor(.review)
        there.paste(nil)
        XCTAssertEqual(titles(.review), ["a", "sub"])
        XCTAssertEqual(titles(.inProgress), ["b"])
        try store.dispatch([.undo])
        XCTAssertEqual(titles(.inProgress), ["a", "sub", "b"])
        BlockClipboard.clear()
    }

    func test_escape_takes_the_task_with_its_subtasks_and_delete_removes_them() throws {
        defer { SharedBoardFixture.clearBoard() }
        try setUpParentAndTwo()
        let here = editor(.inProgress)
        here.setSelectedRange(NSRange(location: 1, length: 0))
        here.cancelOperation(nil)
        XCTAssertEqual(here.pickedRoots.map(\.title), ["a"])
        here.deletePicked()
        XCTAssertEqual(titles(.inProgress), ["b"])
    }
}

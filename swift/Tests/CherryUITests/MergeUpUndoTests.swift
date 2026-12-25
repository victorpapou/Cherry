import AppKit
import XCTest

@testable import CherryApp

/// Backspace joining the note's first line to the title took two ⌘Z.
@MainActor
final class MergeUpUndoTests: XCTestCase {
    func test_one_undo_brings_back_the_joined_first_line() throws {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("a", in: .inProgress)
        let store = SharedBoardFixture.store
        let row = store.snapshot(.inProgress)[0]
        try store.dispatch([.setPageContent(id: row.id, items: [.init(block: "", text: "b\nc")])])
        let before = store.core.page(id: row.id).map(\.text)

        let pane = DetailPaneView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 500),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.contentView = pane
        pane.show(taskId: row.taskId, column: .inProgress, store: store)
        let body = try XCTUnwrap(pane.bodyEditor)
        body.setSelectedRange(NSRange(location: 0, length: 0))
        body.deleteBackward(nil)

        XCTAssertEqual(store.core.snapshot(column: .inProgress)[0].title, "ab")
        XCTAssertNotEqual(store.core.page(id: row.id).map(\.text), before)
        try store.dispatch([.undo])
        XCTAssertEqual(store.core.snapshot(column: .inProgress)[0].title, "a")
        XCTAssertEqual(store.core.page(id: row.id).map(\.text), before)
        try store.dispatch([.redo])
        XCTAssertEqual(store.core.snapshot(column: .inProgress)[0].title, "ab")
        XCTAssertNotEqual(store.core.page(id: row.id).map(\.text), before)
    }
}

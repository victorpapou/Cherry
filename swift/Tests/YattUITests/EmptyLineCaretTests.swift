import AppKit
import XCTest
@testable import YattApp
import YattUI

private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// The caret of an empty last task stands on its row from the start, not
/// right under the line above (owner 2026-12-13, seen after every launch).
@MainActor
final class EmptyLineCaretTests: XCTestCase {
    func test_the_caret_of_an_empty_last_task_is_on_its_row() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("", in: .backlog)
        let store = SharedBoardFixture.store
        store.reloadAll()
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let board = BoardView(store: store)
        board.frame = window.contentView!.bounds
        window.contentView!.addSubview(board)
        func find(_ view: NSView) -> ColumnTextView? {
            if let text = view as? ColumnTextView, text.column == .backlog { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let editor = try XCTUnwrap(find(board))
        window.makeFirstResponder(editor)
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let caret = try XCTUnwrap(editor.subviews.first { $0 is NSTextInsertionIndicator })
        // The line above, then the space between rows.
        let row = editor.textContainerOrigin.y + Typography.taskLineHeight + Layout.rowSpacing
        XCTAssertEqual(caret.frame.minY, row, accuracy: 0.5)
        window.close()
    }
}

import AppKit
import XCTest

@testable import YattApp

/// Copy lost the boxes, Tab moved one line of a selection, undo left the
/// caret where it was.
@MainActor
final class NoteEditingTests: XCTestCase {
    override func setUp() { Clipboard.board = NSPasteboard(name: .init("cherry.tests")) }

    func test_lists_survive_copy_tab_takes_every_line_undo_moves_the_caret() throws {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("a", in: .inProgress)
        let store = SharedBoardFixture.store
        let row = store.snapshot(.inProgress)[0]
        let pane = DetailPaneView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 500),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.contentView = pane
        func page() -> [String] { store.core.page(id: row.id).map(\.text) }
        func open(_ text: String) throws -> PageBodyTextView {
            try store.dispatch([.setPageContent(id: row.id, items: [.init(block: "", text: text)])])
            pane.show(taskId: row.taskId, column: .inProgress, store: store)
            let body = try XCTUnwrap(pane.bodyEditor)
            body.reload()
            window.makeFirstResponder(body)
            return body
        }

        let list = "- [ ] one\n- two"
        var body = try open(list)
        body.selectAll(nil)
        body.copy(nil)
        XCTAssertEqual(Clipboard.board.string(forType: .string), list)
        body.setSelectedRange(NSRange(location: (body.string as NSString).length, length: 0))
        body.insertNewline(nil)
        body.paste(nil)
        body.flush()
        XCTAssertEqual(page(), [list + "\n" + list])

        body = try open("- a\n- b")
        body.selectAll(nil)
        body.insertTab(nil)
        body.flush()
        XCTAssertEqual(page(), ["- a\n  - b"])
        body.insertBacktab(nil)
        body.flush()
        XCTAssertEqual(page(), ["- a\n- b"])

        body = try open("hello world")
        body.setSelectedRange(NSRange(location: 5, length: 0))
        body.insertText("X", replacementRange: body.selectedRange())
        body.flush()
        body.setSelectedRange(NSRange(location: 0, length: 0))
        try store.dispatch([.undo])
        body.reload()
        XCTAssertEqual(body.selectedRange(), NSRange(location: 5, length: 0))
    }
}

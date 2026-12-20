import AppKit
import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class PaneHistoryTests: XCTestCase {
    /// ⌘[ goes to the parent and ⌘] comes back to the subtask.
    func test_command_brackets_walk_the_tree() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("parent")
        SharedBoardFixture.create("child")
        try store.dispatch([.indent(id: store.snapshot(.backlog)[1].id)])
        let rows = store.snapshot(.backlog)
        let pane = DetailPaneView()
        pane.frame = NSRect(x: 0, y: 0, width: 400, height: 600)
        var shown = rows[1].taskId
        pane.onOpenTask = { id in
            shown = id
            pane.show(taskId: id, column: .backlog, store: store)
        }
        pane.show(taskId: shown, column: .backlog, store: store)
        func press(_ code: UInt16) -> Bool {
            pane.performKeyEquivalent(with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        XCTAssertFalse(pane.canTurn(forward: true))
        XCTAssertTrue(press(33))
        XCTAssertEqual(shown, rows[0].taskId)
        XCTAssertTrue(press(30))
        XCTAssertEqual(shown, rows[1].taskId)
        SharedBoardFixture.clearBoard()
    }
}

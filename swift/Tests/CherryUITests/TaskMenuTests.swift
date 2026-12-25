import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp
@testable import CherryUI

/// Phase 3b: the native «Задача» menu. The owner scenario: a move through the
/// menu item moves the focus to the target column onto the moved task (by
/// TaskId) — and ⌘Z pressed in the target column returns both the task and
/// the focus. Menu validation disables what cannot run.
@MainActor
final class TaskMenuTests: XCTestCase {
    private var window: NSWindow?
    private var board: BoardView?

    override func setUp() {
        SharedBoardFixture.clearBoard()
        let board = BoardView(store: SharedBoardFixture.store)
        self.board = board
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView?.addSubview(board)
        board.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        self.window = window
        board.layout()
    }

    override func tearDown() {
        SharedBoardFixture.clearBoard()
        board = nil
        window = nil
    }

    // MARK: - Owner scenario: menu move -> focus target column -> ⌘Z back

    func test_menu_move_focuses_target_column_and_undo_returns_focus() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("alpha")
        SharedBoardFixture.create("beta")
        SharedBoardFixture.create("gamma")
        let board = try XCTUnwrap(board)
        let window = try XCTUnwrap(window)
        let backlogEditor = try XCTUnwrap(board.editorForProbe(.backlog))
        let inProgressEditor = try XCTUnwrap(board.editorForProbe(.inProgress))

        let rows = store.snapshot(.backlog)
        XCTAssertEqual(rows.count, 3)
        let betaTaskId = rows[1].taskId

        window.makeFirstResponder(backlogEditor)
        // Caret inside «beta» (paragraph 2: the placeholder is paragraph 0),
        // 2 units into the title.
        backlogEditor.setCaretForProbe(("alpha" as NSString).length + 1 + 1 + 2)

        let moveToInProgress = NSMenuItem(
            title: "В работе",
            action: #selector(ColumnTextView.menuMoveTo(_:)),
            keyEquivalent: ""
        )
        moveToInProgress.representedObject = ColumnId.inProgress
        backlogEditor.menuMoveTo(moveToInProgress)

        // The task left Backlog and sits in «В работе» with the same TaskId.
        XCTAssertEqual(store.snapshot(.backlog).map(\.title), ["alpha", "gamma"])
        let target = store.snapshot(.inProgress)
        XCTAssertEqual(target.map(\.taskId), [betaTaskId])
        // The focus moved to the target column onto the moved task.
        XCTAssertTrue(
            window.firstResponder === inProgressEditor,
            "the focus must follow the moved task to the target column"
        )
        XCTAssertEqual(
            inProgressEditor.selectedRange().location, 0,
            "the caret sits in the moved task"
        )

        // ⌘Z in the target column: the task and the focus come back.
        inProgressEditor.performUndoForProbe(redo: false)
        XCTAssertEqual(
            store.snapshot(.backlog).map(\.title), ["alpha", "beta", "gamma"],
            "the undo restores the task to Backlog"
        )
        XCTAssertTrue(
            window.firstResponder === backlogEditor,
            "the focus returns to the column the undo brought the task to"
        )
        // «beta» starts after the placeholder newline and «alpha».
        let start = ("alpha" as NSString).length + 1 + 1
        XCTAssertEqual(backlogEditor.selectedRange().location, start)
    }

    // MARK: - Validation

    func test_menu_delete_removes_the_task_under_the_caret() throws {
        SharedBoardFixture.create("alpha")
        SharedBoardFixture.create("beta")
        let board = try XCTUnwrap(board)
        let window = try XCTUnwrap(window)
        let backlogEditor = try XCTUnwrap(board.editorForProbe(.backlog))
        window.makeFirstResponder(backlogEditor)
        // Caret at the start of «beta» (paragraph 2; the placeholder owns 0).
        backlogEditor.setCaretForProbe(("alpha" as NSString).length + 1 + 1)

        backlogEditor.menuDelete(nil)
        XCTAssertEqual(
            SharedBoardFixture.store.snapshot(.backlog).map(\.title), ["alpha"],
            "an empty selection deletes the task under the caret"
        )
    }

    // MARK: - Menu structure (verifiable without assistive access)
}

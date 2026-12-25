import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp

/// Owner 2026-12-13: the modifiers over picked tasks.
@MainActor
final class BlockKeyTests: XCTestCase {
    private var store: BoardStore { SharedBoardFixture.store }

    private func press(_ editor: ColumnTextView, _ key: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        editor.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key
        )!)
    }

    private func make(_ titles: [String]) -> ColumnTextView {
        SharedBoardFixture.clearBoard()
        for title in titles { SharedBoardFixture.create(title, in: .inProgress) }
        let editor = ColumnTextView(column: .inProgress, store: store)
        editor.updateSize(width: 300, viewportHeight: 500)
        editor.apply(rows: editor.fetchRows())
        return editor
    }

    private var titles: [String] { store.snapshot(.inProgress).map(\.title) }
    private func picked(_ editor: ColumnTextView) -> [String] { editor.pickedRoots.map(\.title) }

    func test_shift_arrows_grow_and_shrink_from_the_anchor() {
        defer { SharedBoardFixture.clearBoard() }
        let editor = make(["a", "b", "c"])
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.cancelOperation(nil)
        XCTAssertEqual(picked(editor), ["b"])
        press(editor, 125, .shift)
        XCTAssertEqual(picked(editor), ["b", "c"])
        press(editor, 126, .shift)
        XCTAssertEqual(picked(editor), ["b"])
        press(editor, 126, .shift)
        XCTAssertEqual(picked(editor), ["a", "b"])
        press(editor, 125, .shift)
        XCTAssertEqual(picked(editor), ["b"])
    }

    func test_command_arrows_take_all_picked_and_keep_them_picked() {
        defer { SharedBoardFixture.clearBoard() }
        let editor = make(["a", "b", "c"])
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertEqual(picked(editor), ["a", "b"])
        press(editor, 125, .command)
        XCTAssertEqual(titles, ["c", "a", "b"])
        XCTAssertEqual(picked(editor), ["a", "b"])
        press(editor, 126, .command)
        XCTAssertEqual(titles, ["a", "b", "c"])
    }

    func test_tab_keeps_them_picked_and_any_backspace_deletes_them() {
        defer { SharedBoardFixture.clearBoard() }
        let editor = make(["a", "b", "c"])
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        press(editor, 48)
        XCTAssertEqual(store.snapshot(.inProgress).map(\.depth), [0, 1, 1])
        XCTAssertEqual(picked(editor), ["b", "c"])
        press(editor, 48, .shift)
        XCTAssertEqual(store.snapshot(.inProgress).map(\.depth), [0, 0, 0])
        XCTAssertEqual(titles, ["a", "b", "c"])
        press(editor, 51, .command)
        XCTAssertEqual(titles, ["a"])
    }
}

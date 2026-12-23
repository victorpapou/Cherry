import XCTest

@testable import YattApp
@testable import YattUI

@MainActor final class SubtasksFoldTests: XCTestCase {
    /// Owner 2026-12-23: folding in a note window folded the side pane too.
    func test_the_window_and_the_side_pane_fold_apart() throws {
        let defaults = UserDefaults.standard
        SubtasksFold.isOn = false
        defaults.set(false, forKey: SubtasksFold.windowKey)
        defer {
            SubtasksFold.isOn = false
            defaults.removeObject(forKey: SubtasksFold.windowKey)
            SharedBoardFixture.clearBoard()
        }
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("parent", in: .inProgress)
        let store = SharedBoardFixture.store
        let row = store.snapshot(.inProgress)[0]
        try store.dispatch([.create(column: .inProgress, after: nil, parent: row.id, title: "child")])
        let side = DetailPaneView()
        let notes = NoteWindows(store: store)
        notes.show(row.taskId)
        defer { NSApp.windows.first { $0.contentView === notes.pane(of: row.taskId) }?.close() }
        let window = try XCTUnwrap(notes.pane(of: row.taskId))
        XCTAssertEqual(window.foldKey, SubtasksFold.windowKey)
        XCTAssertEqual(side.foldKey, SubtasksFold.key)
        window.press(fold: true)
        XCTAssertTrue(defaults.bool(forKey: SubtasksFold.windowKey))
        XCTAssertFalse(SubtasksFold.isOn)
        side.press(fold: true)
        side.press(fold: false)
        XCTAssertTrue(defaults.bool(forKey: SubtasksFold.windowKey))
    }
}

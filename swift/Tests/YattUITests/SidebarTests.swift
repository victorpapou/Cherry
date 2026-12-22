import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// The optional sidebar (owner 2026-12-22): off by default; on, it takes the
/// spaces from the bar; the library lists what there is across spaces.
@MainActor
final class SidebarTests: XCTestCase {
    private var saved = false

    override func setUp() {
        saved = SidebarPreference.isOn
        SidebarPreference.isOn = false
    }

    override func tearDown() { SidebarPreference.isOn = saved }

    private func makeScene() -> MainWindowFactory.Scene {
        let scene = MainWindowFactory.make(store: SharedBoardFixture.store, collapsed: true, autosave: false)
        scene.window.setContentSize(NSSize(width: 1173, height: 715))
        scene.window.layoutIfNeeded()
        return scene
    }

    func test_without_the_sidebar_the_window_is_as_before() {
        let scene = makeScene()
        XCTAssertEqual(scene.split.splitViewItems.count, 2)
        XCTAssertFalse(scene.board.tabScroller.isHidden)
    }

    func test_the_sidebar_takes_the_tabs_place_and_gives_it_back() throws {
        let scene = makeScene()
        scene.setSidebar(true)
        let list = try XCTUnwrap(scene.sidebar?.list)
        scene.sidebar?.item.isCollapsed = false
        XCTAssertTrue(scene.board.tabScroller.isHidden, "the spaces stood in two places")
        XCTAssertTrue(SidebarPreference.isOn)
        for space in SharedBoardFixture.store.spaces {
            XCTAssertTrue(list.items.contains(.space(id: space.id)))
        }
        scene.sidebar?.item.isCollapsed = true
        XCTAssertFalse(scene.board.tabScroller.isHidden, "no way left to the other spaces")
        XCTAssertFalse(SidebarPreference.isOn)
    }

    func test_with_the_sidebar_the_headers_stand_in_the_bars_row() {
        let scene = makeScene()
        let low = scene.board.headerLine
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        scene.window.layoutIfNeeded()
        XCTAssertEqual(
            scene.board.headerLine, (Layout.titlebarHeight + Layout.columnHeaderHeight) / 2, accuracy: 0.5,
            "the headers kept a row of their own under an empty bar"
        )
        scene.sidebar?.item.isCollapsed = true
        scene.window.layoutIfNeeded()
        XCTAssertEqual(scene.board.headerLine, low, accuracy: 0.5, "with the tabs the headers stay under them")
    }

    func test_the_archive_lists_every_task_and_closes() throws {
        let scene = makeScene()
        let store = SharedBoardFixture.store
        let column = try XCTUnwrap(store.spaces.first?.columns.first?.id)
        try store.dispatch([.create(column: column, after: nil, parent: nil, title: "в архиве")])
        let row = try XCTUnwrap(store.core.snapshot(column: column).first { $0.title == "в архиве" })
        defer { _ = try? store.dispatch([.delete(ids: [row.id])]) }
        try store.dispatch([.appendNote(id: row.id, markdown: "текст заметки")])
        XCTAssertTrue(
            NotesIndex.all(store).contains { $0.taskId == row.taskId && $0.snippet.contains("текст заметки") },
            "a task with words is missing from the archive"
        )
        scene.toggleArchive()
        XCTAssertNil(scene.board.library, "with the tabs the archive is a popup, not a page")
        let library = try XCTUnwrap(scene.archivePopup?.library)
        let count = store.spaces.flatMap(\.columns).reduce(0) { $0 + store.core.snapshot(column: $1.id).count }
        XCTAssertEqual(library.entries.count, count, "the archive dropped tasks")
        scene.toggleArchive()
        XCTAssertNil(scene.archivePopup)
    }

    func test_with_the_sidebar_the_archive_is_a_page() throws {
        let scene = makeScene()
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        scene.toggleArchive()
        XCTAssertNotNil(scene.board.library, "the sidebar's archive opened as a popup")
        XCTAssertNil(scene.archivePopup)
        scene.toggleArchive()
        XCTAssertNil(scene.board.library)
    }
}

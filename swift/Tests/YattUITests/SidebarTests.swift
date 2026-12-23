import AppKit
import XCTest
import YattFFIBindings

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
            scene.board.headerLine, Layout.titlebarHeight, accuracy: 0.5,
            "«?» has unequal margins above and below in the headers' row"
        )
        scene.sidebar?.item.isCollapsed = true
        scene.window.layoutIfNeeded()
        XCTAssertEqual(scene.board.headerLine, low, accuracy: 0.5, "with the tabs the headers stay under them")
    }

    /// The chosen row's glass ate the right click (owner 2026-12-22).
    func test_a_right_click_on_every_space_row_asks_for_its_menu() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        var asked: [String] = []
        list.onSpaceMenu = { id, _ in asked.append(id) }
        func tables(_ view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
        }
        let table = try XCTUnwrap(tables(list.view).first)
        let current = SharedBoardFixture.store.currentSpace
        let row = try XCTUnwrap(list.items.firstIndex(of: .space(id: current)))
        XCTAssertEqual(table.selectedRow, row)
        let spot = table.convert(NSPoint(x: 80, y: table.rect(ofRow: row).midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: spot, modifierFlags: [], timestamp: 0,
            windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        scene.window.sendEvent(click)
        XCTAssertEqual(asked, [current])
        scene.window.orderOut(nil)
    }

    /// Raised into the bar's row, the headers once drew but took no click.
    func test_the_column_headers_take_clicks_in_the_bars_row() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        func controls(_ view: NSView) -> [HeaderControl] {
            ((view as? HeaderControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
        }
        let head = try XCTUnwrap(scene.window.contentView?.superview)
        let control = try XCTUnwrap(controls(scene.board).first)
        let spot = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        XCTAssertTrue(head.hitTest(spot) === control, "the bar's row swallows the column header")
        scene.window.orderOut(nil)
    }

    /// The plate rides to «New space», and once stayed there after the sheet
    /// was closed (owner 2026-12-22).
    func test_the_plate_rides_to_new_space_and_back_when_its_sheet_closes() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        var asked = 0
        let open = try XCTUnwrap(list.onAddSpace)
        list.onAddSpace = { asked += 1; open() }
        func tables(_ view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
        }
        let table = try XCTUnwrap(tables(list.view).first)
        let row = try XCTUnwrap(list.items.firstIndex(of: .addSpace))
        let chosen = table.selectedRow
        XCTAssertEqual(table.delegate?.tableView?(table, shouldSelectRow: row), false)
        XCTAssertEqual(asked, 0, "the sheet came up inside the click")
        let plate = try XCTUnwrap(table.subviews.first { $0 is TabPlate })
        func settles(on row: Int) {
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            XCTAssertEqual(plate.frame.midY, table.rect(ofRow: row).midY, accuracy: 1)
        }
        settles(on: row)
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(PanelSheet.isFree)
        XCTAssertNil(plate.hitTest(NSPoint(x: plate.frame.midX, y: plate.frame.midY)), "the plate takes the row's click")
        PanelSheet.close()
        settles(on: chosen)
    }

    /// Picking a space reloads the list right after the ride has begun, and
    /// the plate stayed on the row it left (owner 2026-12-22).
    func test_the_plate_follows_the_picked_space_and_the_ride_survives_the_reload() throws {
        let store = SharedBoardFixture.store
        let before = Set(store.spaces.map(\.id))
        try store.createSpace(name: "Second")
        defer {
            for space in store.spaces where !before.contains(space.id) { try? store.deleteSpace(space.id) }
        }
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        list.reload()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        func tables(_ view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
        }
        let table = try XCTUnwrap(tables(list.view).first)
        let plate = try XCTUnwrap(table.subviews.first { $0 is TabPlate })
        let rows = list.items.indices.filter { if case .space = list.items[$0] { true } else { false } }
        XCTAssertGreaterThan(rows.count, 1)
        func settles(on row: Int, _ name: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            XCTAssertEqual(plate.frame.midY, table.rect(ofRow: row).midY, accuracy: 1, name)
        }
        for row in [rows[1], rows[0], rows[1]] {
            table.selectRowIndexes([row], byExtendingSelection: false)
            list.reload()
            settles(on: row, "picked row \(row)")
        }
        // Quick picks, one over the other.
        for row in [rows[0], rows[1], rows[0]] {
            table.selectRowIndexes([row], byExtendingSelection: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        settles(on: rows[0], "quick picks")
    }

    func test_a_space_row_wears_the_tabs_dots_after_a_pause_and_they_open_its_menu() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        var asked: [String] = []
        list.onSpaceMenu = { id, _ in asked.append(id) }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let table = try XCTUnwrap(all(list.view).compactMap { $0 as? NSTableView }.first)
        let row = try XCTUnwrap(list.items.indices.first { if case .space = list.items[$0] { true } else { false } })
        let line = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true))
        let dots = try XCTUnwrap(all(line).first { $0 is DotsButton } as? DotsButton)
        func hit() -> NSView? {
            line.layoutSubtreeIfNeeded()
            let middle = dots.convert(NSPoint(x: dots.bounds.midX, y: dots.bounds.midY), to: table.superview)
            return table.hitTest(middle)
        }
        XCTAssertFalse(hit() === dots, "unseen dots take the row's click")
        let event = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        line.mouseEntered(with: event)
        RunLoop.main.run(until: Date().addingTimeInterval(DotsButton.dwell + 0.4))
        XCTAssertTrue(hit() === dots)
        dots.performClick(nil)
        guard case let .space(id) = list.items[row] else { return XCTFail() }
        XCTAssertEqual(asked, [id])
    }

    func test_a_click_outside_the_space_sheet_closes_it() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        var done = false
        SpaceSheet.ask("New", name: "", icon: SpaceIcons.standard, color: .systemGray, in: scene.window) { _, _ in done = true }
        defer { PanelSheet.close() }
        XCTAssertFalse(PanelSheet.isFree)
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let frame = try XCTUnwrap(scene.window.contentView?.superview)
        let scrim = try XCTUnwrap(frame.subviews.last { String(describing: type(of: $0)) == "Scrim" })
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
            windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        scrim.mouseDown(with: event)
        XCTAssertTrue(PanelSheet.isFree)
        XCTAssertFalse(done, "it closes as «Cancel» does")
    }

    /// A card showed a note's «- [ ]» as raw markdown, run into one line.
    func test_a_cards_checklist_lines_stay_lines_of_their_own() {
        let snippet = NotesIndex.snippet(["What:", "- [ ] one\n- [x] two", "then", "more"])
        XCTAssertEqual(snippet, "What:\n- [ ] one\n- [x] two\nthen more")
        XCTAssertEqual(NotesIndex.checkItem("- [x] two")?.done, true)
        XCTAssertEqual(NotesIndex.checkItem("- [ ] one").map { String($0.text) }, "one")
        XCTAssertNil(NotesIndex.checkItem("- one"))
    }

    /// The card showed markdown and a tick glued to the title.
    func test_a_card_draws_the_note_and_keeps_the_tick_in_its_foot() {
        let preview = CardView.preview(NotesIndex.snippet(["## Head", "- [x] one", "- two", "| a | b |", "| --- | --- |"]))
        let words = preview.string.replacingOccurrences(of: "\u{FFFC}", with: "□")
        XCTAssertEqual(words, "Head\n□one\n□two\na · b")
        var entry = NoteEntry(spaceId: "s", taskId: "t", sectionId: "t", title: "T", snippet: "", place: "A · B")
        XCTAssertEqual(CardView.foot(entry).string, "A · B")
        entry.done = true
        XCTAssertEqual(CardView.foot(entry).string, "\u{FFFC}A · B")
    }

    /// Cards came out nearly square: a long note ends at three lines and
    /// melts, a short one does not, and the tallest card is still wide.
    func test_a_card_reads_two_lines_melts_the_third_and_stays_wide() {
        func card(_ lines: Int, title: String = "Name", cover: String? = nil) -> (height: CGFloat, melts: Bool) {
            let note = (0..<lines).map { "- [ ] item \($0)" }.joined(separator: "\n")
            var entry = NoteEntry(spaceId: "s", taskId: "t", sectionId: "t", title: title, snippet: note, place: "A · B")
            entry.cover = cover
            let card = CardView()
            let height = card.height(of: entry, width: 280)
            card.frame = NSRect(x: 0, y: 0, width: 280, height: height)
            card.show(entry, symbol: SpaceIcons.standard, tint: nil)
            card.layoutSubtreeIfNeeded()
            let labels = (card.subviews.first?.subviews ?? []).compactMap { $0 as? NSTextField }
            return (height, labels.contains { $0.layer?.mask != nil })
        }
        // The name and one line read whole; a third line melts.
        XCTAssertFalse(card(1).melts)
        XCTAssertTrue(card(2).melts)
        XCTAssertEqual(card(9).height, card(2).height)
        // A name on two lines leaves the note one, and it is the third.
        XCTAssertTrue(card(1, title: String(repeating: "long name ", count: 4)).melts)
        XCTAssertFalse(card(0, title: String(repeating: "long name ", count: 4)).melts)
        // The foot comes up to a melted line.
        XCTAssertEqual(card(2).height - card(1).height, 16 - 4)
        let tallest = card(9, title: String(repeating: "long name ", count: 20), cover: "cover.png").height
        XCTAssertLessThan(tallest, 280 * 0.85)
    }

    /// The sidebar's spaces are carried as the header's tabs are.
    func test_a_space_row_is_carried_to_another_place_and_a_click_still_opens_it() throws {
        let store = SharedBoardFixture.store
        let before = store.spaces.map(\.id)
        try store.createSpace(name: "Second")
        try store.createSpace(name: "Third")
        defer {
            for space in store.spaces where !before.contains(space.id) { try? store.deleteSpace(space.id) }
        }
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        scene.board.spaceTabs.show(store.spaces, current: store.currentSpace)
        list.reload()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let table = try XCTUnwrap(all(list.view).compactMap { $0 as? NSTableView }.first)
        func rows() -> [Int] { list.items.indices.filter { if case .space = list.items[$0] { true } else { false } } }
        func mouse(_ type: NSEvent.EventType, _ row: Int, _ dy: CGFloat = 0) throws -> NSEvent {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.minX + 60, y: rect.midY + dy), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        let order = store.spaces.map(\.id)
        let first = rows()[0]
        let height = table.rect(ofRow: first).height
        let open = store.currentSpace
        // A click: picked when let go, the little travel is not a carry.
        let second = rows()[1]
        table.mouseDown(with: try mouse(.leftMouseDown, second))
        table.mouseDragged(with: try mouse(.leftMouseDragged, second, 2))
        XCTAssertEqual(store.currentSpace, open, "a press alone opened the space")
        table.mouseUp(with: try mouse(.leftMouseUp, second, 2))
        XCTAssertEqual(store.currentSpace, order[1])
        XCTAssertEqual(store.spaces.map(\.id), order)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        // A carry, far past the list's end: it stops at the last place, and
        // the space carried is not opened.
        table.mouseDown(with: try mouse(.leftMouseDown, first))
        let up = try mouse(.leftMouseUp, first, 500)
        table.mouseDragged(with: try mouse(.leftMouseDragged, first, 500))
        table.mouseUp(with: up)
        let moved = Array(order.dropFirst()) + [order[0]]
        XCTAssertEqual(store.spaces.map(\.id), moved)
        XCTAssertEqual(store.currentSpace, order[1])
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(rows().map { list.items[$0] }, moved.map { .space(id: $0) })
        for (place, row) in rows().enumerated() {
            let view = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true))
            XCTAssertEqual(view.frame.minY, table.rect(ofRow: rows()[0]).minY + CGFloat(place) * height, accuracy: 0.5)
            XCTAssertEqual(view.alphaValue, 1)
        }
        let plate = try XCTUnwrap(table.subviews.first { $0 is TabPlate })
        XCTAssertEqual(plate.frame.midY, table.rect(ofRow: rows()[0]).midY, accuracy: 1, "the plate is off the open space")
        // The header's order is the same one.
        XCTAssertEqual(scene.board.spaceTabs.spaceIds, moved)
    }

    /// What a tab shows, its row shows: numbers, the countdown, a task over it.
    func test_a_space_row_mirrors_its_header_tab() throws {
        let store = SharedBoardFixture.store
        let before = store.spaces.map(\.id)
        try store.createSpace(name: "Mirrored")
        defer {
            for space in store.spaces where !before.contains(space.id) { try? store.deleteSpace(space.id) }
        }
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        let list = try XCTUnwrap(scene.sidebar?.list)
        let tabs = scene.board.spaceTabs
        tabs.show(store.spaces, current: store.currentSpace)
        list.reload()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let other = try XCTUnwrap(store.spaces.map(\.id).first { $0 != store.currentSpace })
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let table = try XCTUnwrap(all(list.view).compactMap { $0 as? NSTableView }.first)
        let row = try XCTUnwrap(list.items.firstIndex(of: .space(id: other)))
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let face = try XCTUnwrap(all(cell).compactMap { $0 as? TabFace }.first)
        // A task carried over the row is dropped into that space.
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        XCTAssertEqual(tabs.tab(at: point)?.id, other)
        // The countdown to deletion runs on the row too.
        tabs.doom(other) {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(tabs.tab(at: point), "a row on its way out takes no task")
        XCTAssertGreaterThan(face.layer?.sublayers?.filter { $0 is CAShapeLayer }.count ?? 0, 1, "no ring on the row")
        tabs.revive(other)
        XCTAssertEqual(face.layer?.sublayers?.filter { $0 is CAShapeLayer }.count ?? 0, 0)
    }

    /// The archive's filter (owner 2026-12-23): spaces, done or not, a note;
    /// with the search too, and the same button on the page and in the window.
    func test_the_archive_filters_on_the_page_and_in_its_window() throws {
        var note = NoteEntry(spaceId: "a", taskId: "t", sectionId: "t", title: "T", snippet: "", place: "")
        XCTAssertTrue(ArchiveFilter().passes(note))
        XCTAssertFalse(ArchiveFilter(noted: true).passes(note))
        note.noted = true
        note.done = true
        XCTAssertTrue(ArchiveFilter(spaces: ["a", "b"], done: true, noted: true).passes(note))
        XCTAssertFalse(ArchiveFilter(spaces: ["b"]).passes(note))
        XCTAssertFalse(ArchiveFilter(done: false).passes(note))

        let store = SharedBoardFixture.store
        let home = store.currentSpace
        let before = Set(store.snapshot(.backlog).map(\.id))
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        for index in 0..<24 { try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "Sift \(index)")]) }
        let made = store.snapshot(.backlog).filter { !before.contains($0.id) }
        try store.dispatch([.toggle(id: made[0].id)])
        try store.createSpace(name: "Sift")
        let other = store.currentSpace
        try store.dispatch([.create(column: try XCTUnwrap(store.columns.first?.id), after: nil, parent: nil, title: "Sift away")])
        store.selectSpace(home)
        defer {
            store.setFilter(nil)
            scene.closeArchive()
            scene.window.orderOut(nil)
            store.selectSpace(home)
            try? store.deleteSpace(other)
            for column in store.columns.map(\.id) {
                try? store.dispatch([.delete(ids: store.snapshot(column).filter { $0.title.hasPrefix("Sift") }.map(\.id))])
            }
        }
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        func check(_ library: LibraryView, _ state: String) throws {
            func pick(_ title: String) throws {
                let menu = library.filter.menu()
                menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }, title))
            }
            func on() -> [String] { library.filter.menu().items.filter { $0.state == .on }.map(\.title) }
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            let button = library.filter.view
            let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let root = try XCTUnwrap(button.window?.contentView?.superview)
            XCTAssertTrue(root.hitTest(root.convert(middle, from: nil))?.isDescendant(of: button) ?? false, "covered: \(state)")
            let all = library.entries.count
            XCTAssertGreaterThan(all, 24, state)
            try pick("Sift")
            XCTAssertEqual(library.entries.map(\.title), ["Sift away"], state)
            XCTAssertEqual(on(), ["Sift"], state)
            XCTAssertNotNil(button.accessibilityValue(), state)
            try pick(L10n.Archive.reset)
            XCTAssertEqual(library.entries.count, all, state)
            XCTAssertNil(button.accessibilityValue(), state)
            try pick(L10n.Archive.done)
            XCTAssertTrue(library.entries.allSatisfy(\.done) && !library.entries.isEmpty, state)
            try pick(L10n.Archive.open)
            XCTAssertEqual(on(), [L10n.Archive.open], "one or the other: \(state)")
            store.setFilter("Sift 1")
            library.reload()
            XCTAssertTrue(!library.entries.isEmpty && library.entries.allSatisfy { !$0.done && $0.title.hasPrefix("Sift 1") }, state)
            store.setFilter(nil)
            try pick("Sift")
            try pick(L10n.Archive.noted)
            XCTAssertTrue(library.entries.isEmpty, state)
            let words = library.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == L10n.Sidebar.archiveNothing }
            XCTAssertEqual(words?.isHidden, false, "an empty page says so: \(state)")
            try pick(L10n.Archive.reset)
            XCTAssertEqual(library.entries.count, all, state)
        }
        scene.setSidebar(true)
        scene.showArchivePage()
        try check(try XCTUnwrap(scene.board.library), "page")
        scene.inspectorItem.isCollapsed = false
        try check(try XCTUnwrap(scene.board.library), "beside the pane")
        let middle = scene.board.library!.filter.view
        XCTAssertEqual(
            middle.convert(middle.bounds, to: nil).maxX, scene.board.convert(scene.board.safeAreaRect, to: nil).maxX - 8,
            accuracy: 1, "at the edge of the page")
        chrome.set(full: true)
        XCTAssertTrue(scene.board.library!.filter.view.superview === scene.board, "no bar in full screen")
        chrome.set(full: false)
        try check(try XCTUnwrap(scene.board.library), "out of full screen")
        scene.board.showLibrary(false)
        XCTAssertEqual(scene.board.filterItem?.isHidden, true)
        XCTAssertFalse(scene.board.subviews.contains { $0 is GlassButton && $0.toolTip == L10n.Archive.filter }, "left behind")

        scene.setSidebar(false)
        scene.showArchiveWindow()
        let library = try XCTUnwrap(scene.archivePopup?.library)
        try check(library, "window")
        // The cards go under its head and are not to be clicked there.
        let scroll = try XCTUnwrap(library.list.enclosingScrollView)
        XCTAssertEqual(scroll.contentInsets.top, Layout.titlebarHeight)
        XCTAssertEqual(scroll.scrolledDown, 0, accuracy: 0.5, "at rest below the head")
        let first = (library.list as? NSCollectionView)?.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(try XCTUnwrap(first).frame.minY, 2, accuracy: 0.1, "the cards are whole in the window too")
        let veil = try XCTUnwrap(library.subviews.first { $0 is HeadVeil })
        XCTAssertEqual(veil.alphaValue, 0, "bare at rest")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 10))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(veil.alphaValue, 1, "the cards blur under it")
        let root = try XCTUnwrap(library.window?.contentView?.superview)
        let under = library.convert(NSPoint(x: library.bounds.midX - 60, y: library.isFlipped ? 40 : library.bounds.maxY - 40), to: nil)
        XCTAssertFalse(root.hitTest(root.convert(under, from: nil))?.isDescendant(of: library.list) ?? false)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(scroll.verticalScroller).frame.minY, Layout.titlebarHeight)
    }

    /// The page cut its cards with a hard edge, and its knob ran down beside
    /// the timer: the ends melt and the knob stops as in the columns.
    func test_the_archive_melts_at_both_ends_and_its_knob_clears_the_footer() throws {
        let store = SharedBoardFixture.store
        let scene = makeScene()
        scene.window.setContentSize(NSSize(width: 800, height: 600))
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let before = Set(store.snapshot(.backlog).map(\.id))
        for index in 0..<40 { try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "Card \(index)")]) }
        defer { try? store.dispatch([.delete(ids: store.snapshot(.backlog).map(\.id).filter { !before.contains($0) })]) }
        scene.showArchivePage()
        defer { scene.board.showLibrary(false) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let page = try XCTUnwrap(scene.board.subviews.compactMap { $0 as? LibraryView }.first)
        let scroll = try XCTUnwrap(page.subviews.compactMap { $0 as? SoftScrollView }.first)
        let knob = try XCTUnwrap(scroll.verticalScroller)
        let bar = scene.board.safeAreaInsets.top
        XCTAssertEqual(page.frame.minY, 0, accuracy: 0.5, "the cards go up under the bar")
        XCTAssertEqual(scroll.contentInsets.top, bar, accuracy: 0.5)
        let title = scene.board.libraryTitle
        XCTAssertEqual(title.stringValue, L10n.Sidebar.archive)
        XCTAssertEqual(title.frame.midY + Typography.columnTitleInkLift, bar / 2, accuracy: 0.5, "on the lights' line")
        XCTAssertEqual(scroll.contentView.bounds.minY, -bar, accuracy: 0.5, "at rest they stand below it")
        let cards = try XCTUnwrap(page.list as? NSCollectionView)
        func firstCard() -> CGFloat? { cards.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.minY }
        XCTAssertEqual(try XCTUnwrap(firstCard()), 2, accuracy: 0.1, "close under the bar and whole: at -1 it cut their top edge")
        XCTAssertTrue(scene.window.titlebarAppearsTransparent, "the head is the columns' own, under a clear bar")
        XCTAssertGreaterThanOrEqual(knob.frame.minY, bar - 0.5)
        XCTAssertLessThanOrEqual(knob.frame.maxY, scroll.bounds.height - Layout.columnFooterHeight + 0.5)
        func ink(_ down: CGFloat) throws -> CGFloat {
            let mask = try XCTUnwrap(scroll.contentView.layer?.mask as? CAGradientLayer)
            let at = down / scroll.bounds.height
            let places = try XCTUnwrap(mask.locations).map { CGFloat(truncating: $0) }
            let colors = try XCTUnwrap(mask.colors as? [CGColor]).map(\.alpha)
            let next = places.firstIndex { $0 >= at } ?? places.count - 1
            return colors[next]
        }
        XCTAssertEqual(try ink(scroll.bounds.height - 4), 0, "the foot melts over the footer")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(try ink(1), 1, "the cards go under the band whole")
        XCTAssertTrue(page.subviews.contains { $0 is HeadVeil && !$0.isHidden && $0.frame.height == Layout.titlebarHeight })

        // Full screen has no bar over the page: below the controls, melting.
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        chrome.set(full: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(page.frame.minY, scene.board.safeAreaInsets.top, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(firstCard()), 2, accuracy: 0.1, "as close in full screen")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertLessThan(try ink(1), 0.1)
        chrome.set(full: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(page.frame.minY, 0, accuracy: 0.5)
        XCTAssertTrue(scene.window.titlebarAppearsTransparent)
        scene.board.showLibrary(false)
        XCTAssertTrue(scene.window.titlebarAppearsTransparent)
        XCTAssertNil(title.superview, "the name goes with the page")
    }

    /// The foot's tick stood off the bullets above it and its words off
    /// theirs. Measured by the ink, over the card's own edge.
    func test_a_cards_signs_share_an_axis_and_its_words_an_edge() throws {
        for (note, signed) in [("- Hhh", true), ("- [ ] Hhh", true), ("- [x] Hhh", true), ("Hhh", false), ("", false)] {
            for done in [true, false] {
                var entry = NoteEntry(
                    spaceId: "s", taskId: "t", sectionId: "t", title: "Hhh", snippet: note, place: "Hhh · B"
                )
                entry.done = done
                let card = CardView()
                card.frame = NSRect(x: 0, y: 0, width: 280, height: card.height(of: entry, width: 280))
                card.show(entry, symbol: SpaceIcons.standard, tint: nil)
                card.layoutSubtreeIfNeeded()
                let parts = card.subviews.first?.subviews ?? []
                let plate = try XCTUnwrap(parts.first { $0 is BadgeView }).frame.minX
                let labels = parts.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                /// The ink's stretches from the left, in the card's points.
                func ink(_ label: NSTextField) throws -> [ClosedRange<CGFloat>] {
                    let rep = try XCTUnwrap(label.bitmapImageRepForCachingDisplay(in: label.bounds))
                    label.cacheDisplay(in: label.bounds, to: rep)
                    let scale = CGFloat(rep.pixelsWide) / label.bounds.width
                    var runs: [ClosedRange<CGFloat>] = [], start: Int?
                    for x in 0..<Int(60 * scale) {
                        let inked = (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.06 }
                        if inked { start = start ?? x } else if let from = start {
                            runs.append(label.frame.minX + CGFloat(from) / scale ... label.frame.minX + CGFloat(x) / scale)
                            start = nil
                        }
                    }
                    return runs
                }
                let what = "\(note), done \(done)"
                let title = try ink(labels[0])[0].lowerBound
                XCTAssertEqual(title, plate, accuracy: 0.6, what)
                let foot = try ink(try XCTUnwrap(labels.last))
                let axis = plate + 6, edge = plate + 17.5
                if done {
                    XCTAssertEqual((foot[0].lowerBound + foot[0].upperBound) / 2, axis, accuracy: 0.6, what)
                    XCTAssertEqual(foot[1].lowerBound, edge, accuracy: 0.6, what)
                } else {
                    XCTAssertEqual(foot[0].lowerBound, plate, accuracy: 0.6, what)
                }
                guard !note.isEmpty else { continue }
                let line = try ink(labels[1])
                if signed {
                    XCTAssertEqual((line[0].lowerBound + line[0].upperBound) / 2, axis, accuracy: 0.6, what)
                    XCTAssertEqual(line[1].lowerBound, edge, accuracy: 0.6, what)
                } else {
                    XCTAssertEqual(line[0].lowerBound, plate, accuracy: 0.6, what)
                }
            }
        }
    }

    /// «Положение спейсов» (owner 2026-12-23) comes up where the spaces stand
    /// and only there; a space keeps its own menu.
    func test_the_position_menu_follows_the_spaces() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.8)) }
        func places() throws -> [NSMenuItem] {
            let menu = scene.placeMenu()
            XCTAssertEqual(menu.items.map(\.title), [L10n.Sidebar.place])
            return try XCTUnwrap(menu.items.first?.submenu).items
        }
        func pick(_ item: NSMenuItem) { NSApp.sendAction(item.action!, to: item.target, from: item) }
        wait()
        let bar = scene.window.frame.height - Layout.titlebarHeight / 2
        let tabs = scene.board.spaceTabs
        let onTab = try XCTUnwrap((0..<400).map { NSPoint(x: CGFloat($0), y: bar) }
            .first { tabs.hasTab(at: NSPoint(x: $0.x - 10, y: bar)) })
        let free = NSPoint(x: 700, y: bar), board = NSPoint(x: 700, y: 200)
        XCTAssertTrue(scene.takesPlaceMenu(at: free), "the bar")
        XCTAssertFalse(scene.takesPlaceMenu(at: onTab), "a tab lost its own menu")
        XCTAssertFalse(scene.takesPlaceMenu(at: board), "the board")
        XCTAssertEqual(try places().map(\.state), [.on, .off])

        pick(try places()[1])
        wait()
        XCTAssertTrue(scene.sidebarShown)
        let list = try XCTUnwrap(scene.sidebar?.list)
        let edge = list.view.convert(list.view.bounds, to: nil)
        XCTAssertTrue(scene.takesPlaceMenu(at: NSPoint(x: edge.midX, y: edge.midY)), "the sidebar's empty middle")
        XCTAssertTrue(scene.takesPlaceMenu(at: NSPoint(x: edge.maxX - 20, y: bar)), "the sidebar's head")
        XCTAssertTrue(scene.takesPlaceMenu(at: NSPoint(x: edge.midX, y: edge.minY + 20)), "«Настройки»")
        XCTAssertFalse(scene.takesPlaceMenu(at: free), "the bar has no spaces now")
        let rows = (Int(edge.minY)...Int(edge.maxY)).map { NSPoint(x: edge.midX, y: CGFloat($0)) }
        let row = try XCTUnwrap(rows.first { list.spaceRow(at: $0) != nil })
        XCTAssertFalse(scene.takesPlaceMenu(at: row), "a space's row lost its own menu")
        XCTAssertEqual(try places().map(\.state), [.off, .on])

        pick(try places()[1])
        XCTAssertTrue(scene.sidebarShown, "the ticked place moved the spaces")
        pick(try places()[0])
        wait()
        XCTAssertFalse(scene.sidebarShown)
    }

    /// The board's head is one with the archive's (owner 2026-12-23): the rows
    /// scroll away under it, rest below it, and hear nothing from there.
    func test_the_columns_rows_go_under_the_head_and_rest_below_it() throws {
        let store = SharedBoardFixture.store
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        let before = Set(store.snapshot(.backlog).map(\.id))
        for index in 0..<60 { try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "Row \(index)")]) }
        defer {
            chrome.set(full: false)
            scene.window.orderOut(nil)
            try? store.dispatch([.delete(ids: store.snapshot(.backlog).map(\.id).filter { !before.contains($0) })])
        }
        func check(_ state: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            scene.window.layoutIfNeeded()
            let board = scene.board
            let editor = try XCTUnwrap(board.editorForProbe(.backlog))
            let scroll = try XCTUnwrap(editor.enclosingScrollView)
            let clip = scroll.contentView
            XCTAssertEqual(scroll.convert(NSPoint.zero, to: board).y, 0, accuracy: 0.5, "up to the window's top: \(state)")
            XCTAssertEqual(scroll.contentInsets.top, board.headerLine, accuracy: 0.5, state)
            XCTAssertEqual(scroll.scrolledDown, 0, accuracy: 0.5, "at rest below the head: \(state)")
            let knob = try XCTUnwrap(scroll.verticalScroller)
            XCTAssertGreaterThanOrEqual(knob.frame.minY, board.headerLine - 0.5, state)
            // Down and back up by the caret: the first row comes out whole.
            editor.scrollRangeToVisible(NSRange(location: editor.string.utf16.count, length: 0))
            XCTAssertGreaterThan(scroll.scrolledDown, 100, state)
            XCTAssertEqual(editor.openRect.minY, clip.bounds.minY + board.headerLine, accuracy: 0.5, state)
            let content = try XCTUnwrap(scene.window.contentView)
            let under = board.convert(NSPoint(x: clip.convert(clip.bounds, to: board).minX + 150, y: board.headerLine - 3), to: content.superview)
            XCTAssertFalse(content.hitTest(under)?.isDescendant(of: editor) ?? false, "the head keeps the clicks: \(state)")
            editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
            XCTAssertLessThan(scroll.scrolledDown, 12, "the first row is not left under the head: \(state)")
            clip.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
            scroll.reflectScrolledClipView(clip)
        }
        // The new rows drew the column down after the caret: back to the top.
        let made = try XCTUnwrap(scene.board.editorForProbe(.backlog)?.enclosingScrollView)
        made.contentView.scroll(to: NSPoint(x: 0, y: -made.contentInsets.top))
        try check("tabs")
        scene.setSidebar(true)
        try check("sidebar")
        chrome.set(full: true)
        try check("full screen")
        chrome.set(full: false)
        scene.setSidebar(false)
        try check("tabs again")
    }

    /// Every column of every space keeps its scroll (owner 2026-12-23): a
    /// space change builds the columns anew, and they all came back at the top.
    func test_the_columns_keep_their_scroll_over_other_spaces() throws {
        let store = SharedBoardFixture.store
        let home = store.currentSpace
        let columns = store.columns.map(\.id)
        let before = Dictionary(uniqueKeysWithValues: columns.map { ($0, Set(store.snapshot($0).map(\.id))) })
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        let long = Array(columns.prefix(2))
        for column in long {
            for index in 0..<50 { try store.dispatch([.create(column: column, after: nil, parent: nil, title: "Row \(index), long enough to wrap in a narrow column")]) }
        }
        defer {
            scene.window.orderOut(nil)
            store.selectSpace(home)
            store.spaces.filter { $0.name == "Scroll" }.forEach { try? store.deleteSpace($0.id) }
            store.columns.filter { !columns.contains($0.id) }.forEach { try? store.deleteColumn($0.id, moveTo: columns[0]) }
            for column in long {
                try? store.dispatch([.delete(ids: store.snapshot(column).map(\.id).filter { !before[column]!.contains($0) })])
            }
        }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            scene.window.layoutIfNeeded()
        }
        func scroll(_ column: ColumnId) throws -> NSScrollView {
            try XCTUnwrap(scene.board.editorForProbe(column)?.enclosingScrollView)
        }
        func put(_ down: CGFloat, in column: ColumnId) throws {
            let view = try scroll(column)
            view.contentView.scroll(to: NSPoint(x: 0, y: down - view.contentInsets.top))
            view.reflectScrolledClipView(view.contentView)
        }
        func check(_ state: String) throws {
            settle()
            XCTAssertEqual(try scroll(long[0]).scrolledDown, 333, accuracy: 1, state)
            XCTAssertEqual(try scroll(long[1]).scrolledDown, 777, accuracy: 1, state)
        }
        settle()
        try put(333, in: long[0])
        try put(777, in: long[1])
        try check("at rest")
        try store.createSpace(name: "Scroll")
        let other = store.currentSpace
        settle()
        let fresh = try XCTUnwrap(store.columns.first?.id)
        XCTAssertEqual(try scroll(fresh).scrolledDown, 0, accuracy: 1, "a new space starts at its top")
        for index in 0..<50 { try store.dispatch([.create(column: fresh, after: nil, parent: nil, title: "Other \(index)")]) }
        settle()
        try put(222, in: fresh)
        store.selectSpace(home)
        try check("back from a new space")
        store.selectSpace(other)
        settle()
        XCTAssertEqual(try scroll(fresh).scrolledDown, 222, accuracy: 1, "the other space keeps its own")
        store.selectSpace(home)
        store.selectSpace(other)
        store.selectSpace(home)
        try check("quick turns there and back")
        scene.setSidebar(true)
        try check("the sidebar")
        store.selectSpace(other)
        store.selectSpace(home)
        try check("another space beside the sidebar")
        scene.showArchivePage()
        settle()
        scene.board.showLibrary(false)
        try check("the archive")
        scene.setSidebar(false)
        store.selectSpace(other)
        settle()
        store.selectSpace(home)
        try check("the sidebar shut and another space at once")
        try store.addColumn(name: "Scroll")
        try check("a new column")
    }

    /// After another space or a changed set of columns the names stood 4 pt
    /// above the bar's middle and the columns' lines stuck 8 pt out over the
    /// header's (owner 2026-12-23): new columns came with the low row's height.
    func test_the_headers_keep_the_bars_middle_whatever_changes() throws {
        let store = SharedBoardFixture.store
        let home = store.currentSpace
        let columns = store.columns.map(\.id)
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        defer {
            chrome.set(full: false)
            scene.window.orderOut(nil)
            store.selectSpace(home)
            store.spaces.filter { $0.name == "Line" }.forEach { try? store.deleteSpace($0.id) }
            store.columns.filter { !columns.contains($0.id) }.forEach { try? store.deleteColumn($0.id, moveTo: columns[0]) }
        }
        func all<T: NSView>(_ kind: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(kind, in: $0) }
        }
        func check(raised: Bool, _ state: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            scene.window.layoutIfNeeded()
            let board = scene.board
            let row = raised ? Layout.titlebarHeight : Layout.columnHeaderHeight
            if raised { XCTAssertEqual(board.headerLine, Layout.titlebarHeight, accuracy: 0.5, state) }
            let views = all(ColumnView.self, in: board)
            XCTAssertEqual(views.count, store.columns.count, state)
            for view in views {
                let lines = try XCTUnwrap(view.superview as? ColumnsContainerView)
                XCTAssertEqual(
                    lines.convert(NSPoint(x: 0, y: lines.headHeight), to: board).y, board.headerLine, accuracy: 0.5,
                    "the columns' lines miss the header's: \(state)")
                for name in all(HeaderControl.self, in: view) {
                    XCTAssertEqual(
                        name.convert(NSPoint(x: 0, y: name.bounds.midY), to: board).y, board.headerLine - row / 2,
                        accuracy: 0.5, "a name off the middle: \(state)")
                }
            }
        }
        try check(raised: false, "at rest")
        try store.createSpace(name: "Line")
        try check(raised: false, "another space, tabs")
        scene.setSidebar(true)
        try check(raised: true, "sidebar")
        store.selectSpace(home)
        try check(raised: true, "another space")
        try store.addColumn(name: "Line")
        try check(raised: true, "a new column")
        try store.deleteColumn(try XCTUnwrap(store.columns.first { !columns.contains($0.id) }).id, moveTo: columns[0])
        try check(raised: true, "a column gone")
        scene.inspectorItem.isCollapsed = false
        try check(raised: true, "pane")
        scene.window.setContentSize(NSSize(width: 800, height: 600))
        try check(raised: true, "narrow")
        scene.showArchivePage()
        scene.board.showLibrary(false)
        try check(raised: true, "after the archive")
        chrome.set(full: true)
        try check(raised: true, "full screen")
        store.selectSpace(try XCTUnwrap(store.spaces.first { $0.name == "Line" }).id)
        try check(raised: true, "another space, full screen")
        chrome.set(full: false)
        try check(raised: true, "out of full screen")
        scene.inspectorItem.isCollapsed = true
        try check(raised: true, "pane shut")
        // Another space while the headers are still on their way.
        scene.setSidebar(false)
        store.selectSpace(home)
        try check(raised: false, "sidebar shut and another space at once")
        scene.setSidebar(true)
        store.selectSpace(try XCTUnwrap(store.spaces.first { $0.name == "Line" }).id)
        try check(raised: true, "sidebar and another space at once")
    }

    /// The archive stood in the sidebar and in the bar at once (owner
    /// 2026-12-23): its button is there only with the sidebar away and the
    /// archive shut, whatever the pane, the window's width and full screen.
    func test_the_archive_has_one_way_in_at_a_time() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        defer { chrome.set(full: false) }
        let button = try XCTUnwrap(scene.archiveButton)
        func check(_ shown: Bool, _ state: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            XCTAssertEqual(!button.isHidden, shown, state)
            XCTAssertEqual(button.alphaValue, shown ? 1 : 0, accuracy: 0.01, state)
        }
        for (full, pane, width) in [(false, false, 1173.0), (false, true, 1173), (false, false, 800), (true, true, 1173)] {
            let state = "full \(full), pane \(pane), width \(width)"
            scene.window.setContentSize(NSSize(width: width, height: 715))
            scene.inspectorItem.isCollapsed = !pane
            chrome.set(full: full)
            check(true, "board, \(state)")
            scene.showArchiveWindow()
            check(false, "archive's window, \(state)")
            scene.closeArchive()
            check(true, "window shut, \(state)")
            scene.setSidebar(true)
            check(false, "sidebar, \(state)")
            scene.showArchivePage()
            check(false, "archive's page, \(state)")
            scene.board.showLibrary(false)
            check(false, "page shut, \(state)")
            NotificationCenter.default.post(name: BoardStore.spaceChanged, object: nil)
            check(false, "another space, \(state)")
            scene.setSidebar(false)
            check(true, "sidebar shut, \(state)")
        }
        // Turned back half way: it comes back whole.
        scene.showArchiveWindow()
        scene.closeArchive()
        check(true, "turned back")
    }

    /// It went in one blink: a fade passes through the middle.
    func test_the_archive_button_fades_by_steps() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let button = try XCTUnwrap(scene.archiveButton)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        for on in [true, false] {
            var steps = [button.alphaValue]
            scene.setSidebar(on)
            let end = Date().addingTimeInterval(0.7)
            while Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
                if button.alphaValue != steps.last { steps.append(button.alphaValue) }
            }
            XCTAssertGreaterThan(steps.filter { $0 > 0.1 && $0 < 0.9 }.count, 5, "\(steps)")
            XCTAssertEqual(steps, on ? steps.sorted(by: >) : steps.sorted(), "it flickered")
        }
    }

    /// With the button away its place is the headers': the last «+» stands at
    /// the board's own margin and takes the click there.
    func test_nothing_is_kept_empty_where_the_archive_button_was() throws {
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let button = try XCTUnwrap(scene.archiveButton)
        let place = button.convert(button.bounds, to: nil)
        scene.setSidebar(true)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let head = try XCTUnwrap(scene.window.contentView?.superview)
        let hit = try XCTUnwrap(head.hitTest(NSPoint(x: place.midX, y: place.midY)))
        XCTAssertTrue(hit.isDescendant(of: scene.board), "\(type(of: hit)) swallows the header under it")
    }

    /// The line a long note was cut at stood 2 pt left of the others: its
    /// words are found by their leftmost ink, line by line.
    func test_the_cut_line_of_a_card_stands_under_the_others() throws {
        for item in ["- [ ] ", "- "] {
            let note = Array(repeating: item + "Hhh", count: 5).joined(separator: "\n")
            let entry = NoteEntry(spaceId: "s", taskId: "t", sectionId: "t", title: "Name", snippet: note, place: "A · B")
            let card = CardView()
            card.frame = NSRect(x: 0, y: 0, width: 280, height: card.height(of: entry, width: 280))
            card.show(entry, symbol: SpaceIcons.standard, tint: nil)
            card.layoutSubtreeIfNeeded()
            let words = try XCTUnwrap(card.subviews.first?.subviews.compactMap { $0 as? NSTextField }
                .first { $0.stringValue.contains("Hhh") })
            XCTAssertNotNil(words.layer?.mask, "the note is not cut")
            words.layer?.mask = nil
            let rep = try XCTUnwrap(words.bitmapImageRepForCachingDisplay(in: words.bounds))
            words.cacheDisplay(in: words.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / words.bounds.width
            // Past the sign, before the words' first letter ends.
            let from = Int(17 * scale)
            let edges = (0..<2).map { line -> Int? in
                let rows = Int((CGFloat(line) * 16 + 3) * scale)..<Int((CGFloat(line) * 16 + 13) * scale)
                return (from..<rep.pixelsWide).first { x in
                    rows.contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.2 }
                }
            }
            XCTAssertNotNil(edges[0])
            XCTAssertEqual(edges[1], edges[0], item)
        }
    }

    /// In the smallest window beside the sidebar one card stretched over the
    /// whole page, 532 wide.
    func test_the_archive_never_stretches_one_card_over_a_small_window() {
        for room in stride(from: CGFloat(300), through: 960, by: 1) {
            let (count, width) = CardGrid.fit(room)
            let row = CGFloat(count) * (width + 16) - 16
            XCTAssertLessThanOrEqual(row, room)
            XCTAssertLessThanOrEqual(width, count == 1 ? 360 : 428, "at \(room)")
            if count > 1 { XCTAssertGreaterThanOrEqual(width, 240, "at \(room)") }
        }
        XCTAssertEqual(CardGrid.fit(800 - 220 - 48).count, 2)
        XCTAssertEqual(CardGrid.fit(960).count, 3)
        XCTAssertEqual(CardGrid.fit(960).width, 309)
    }

    func test_the_archive_lists_every_task_and_closes() throws {
        let scene = makeScene()
        // The archive's window takes the keys only over a window on screen.
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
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
        XCTAssertNil(scene.board.library, "the archive comes in its window, not as a page")
        let library = try XCTUnwrap(scene.archivePopup?.library)
        let count = store.spaces.flatMap(\.columns).reduce(0) { $0 + store.core.snapshot(column: $1.id).count }
        XCTAssertEqual(library.entries.count, count, "the archive dropped tasks")
        scene.toggleArchive()
        XCTAssertNil(scene.archivePopup)
    }

    /// A double click opens the note's own window, and the first click of the
    /// two does nothing on its own; a lone click still opens the note.
    func test_a_double_click_on_a_card_opens_its_window_and_not_its_pane() throws {
        let store = SharedBoardFixture.store
        let before = Set(store.snapshot(.backlog).map(\.id))
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "Двойной")])
        defer { try? store.dispatch([.delete(ids: store.snapshot(.backlog).map(\.id).filter { !before.contains($0) })]) }
        let scene = makeScene()
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let notes = NoteWindows(store: store)
        var panes: [String] = [], windows: [String] = []
        scene.onOpenNote = { panes.append($0.taskId) }
        scene.onOpenNoteWindow = {
            windows.append($0.taskId)
            notes.show($0.taskId)
        }
        func click(_ library: LibraryView, _ counts: [Int]) throws -> String {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let list = try XCTUnwrap(library.list as? NSCollectionView)
            let index = try XCTUnwrap(library.entries.firstIndex { $0.title == "Двойной" })
            list.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .top)
            list.layoutSubtreeIfNeeded()
            let card = try XCTUnwrap(list.item(at: index)?.view as? CardView)
            for count in counts {
                card.mouseUp(with: try XCTUnwrap(NSEvent.mouseEvent(
                    with: .leftMouseUp, location: card.convert(NSPoint(x: 40, y: 40), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: card.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                    clickCount: count, pressure: 0
                )))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(LibraryView.clickWait + 0.1))
            return library.entries[index].taskId
        }
        scene.showArchivePage()
        let page = try XCTUnwrap(scene.board.library)
        let id = try click(page, [1, 2])
        XCTAssertEqual(windows, [id])
        XCTAssertEqual(panes, [], "the first click opened the pane too")
        let window = try XCTUnwrap(notes.pane(of: id)?.window)
        defer { window.close() }
        _ = try click(page, [1, 2])
        XCTAssertEqual(windows, [id, id])
        XCTAssertEqual(notes.openTaskIds, [id])
        XCTAssertTrue(notes.pane(of: id)?.window === window, "a second window for one note")
        _ = try click(page, [1])
        XCTAssertEqual(panes, [id])
        scene.board.showLibrary(false)

        scene.showArchiveWindow()
        _ = try click(try XCTUnwrap(scene.archivePopup?.library), [1, 2])
        XCTAssertEqual(windows, [id, id, id])
        XCTAssertEqual(panes, [id])
        XCTAssertNil(scene.archivePopup, "the archive stays over the note's window")
    }

    func test_with_the_sidebar_the_row_opens_a_page_and_the_keys_a_window() throws {
        let scene = makeScene()
        // The archive's window takes the keys only over a window on screen.
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        scene.setSidebar(true)
        scene.sidebar?.item.isCollapsed = false
        scene.sidebar?.list.onArchive?()
        XCTAssertNotNil(scene.board.library, "the sidebar's row did not open the page")
        scene.toggleArchive()
        XCTAssertNil(scene.board.library)
        scene.toggleArchive()
        XCTAssertNotNil(scene.archivePopup, "⇧⌘A did not open the window")
        scene.toggleArchive()
        XCTAssertNil(scene.archivePopup)
    }
}

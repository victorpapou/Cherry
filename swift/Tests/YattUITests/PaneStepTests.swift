import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp
@testable import YattUI

/// Owner 2026-12-22: chevrons step between tasks of one level, and the
/// subtasks fold into a pill level with the timer's buttons.
@MainActor
final class PaneStepTests: XCTestCase {
    private func pane(_ width: CGFloat = 440) -> (DetailPaneView, NSWindow) {
        let pane = DetailPaneView()
        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = pane
        return (pane, window)
    }

    private func settle(_ window: NSWindow, _ time: TimeInterval = 0.1) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(time))
        window.layoutIfNeeded()
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    override func setUp() async throws {
        SharedBoardFixture.clearBoard()
        SubtasksFold.isOn = false
    }

    override func tearDown() async throws {
        SubtasksFold.isOn = false
        SharedBoardFixture.clearBoard()
    }

    func test_the_chevrons_step_within_one_level() throws {
        let store = SharedBoardFixture.store
        for title in ["c", "b", "a"] { SharedBoardFixture.create(title, in: .inProgress) }
        let top = store.snapshot(.inProgress)
        var after: String?
        for title in ["x", "y"] {
            try store.dispatch([.create(column: .inProgress, after: after, parent: top[0].id, title: title)])
            after = store.snapshot(.inProgress).first { $0.title == title }?.id
        }
        let (pane, window) = pane()
        defer { window.close() }
        var places: [PanePlace?] = []
        var shown = top[0].taskId
        pane.onPlace = { places.append($0) }
        pane.onOpenTask = { id in
            shown = id
            pane.show(taskId: id, column: .inProgress, store: store)
        }
        pane.show(taskId: shown, column: .inProgress, store: store)
        XCTAssertEqual(places.last??.index, 0)
        XCTAssertEqual(places.last??.count, 3)
        // Over the subtasks, to the next task of the same level.
        pane.step(1)
        XCTAssertEqual(shown, top[1].taskId)
        XCTAssertEqual(places.last??.index, 1)
        pane.step(-1)
        pane.step(-1)
        XCTAssertEqual(shown, top[0].taskId, "nothing above the first one")
        // Among subtasks the parent's level is out of reach.
        let rows = store.snapshot(.inProgress)
        let x = try XCTUnwrap(rows.first { $0.title == "x" }), y = try XCTUnwrap(rows.first { $0.title == "y" })
        pane.show(taskId: x.taskId, column: .inProgress, store: store)
        XCTAssertEqual(places.last??.count, 2)
        pane.step(1)
        XCTAssertEqual(shown, y.taskId)
        pane.step(1)
        XCTAssertEqual(shown, y.taskId)
    }

    /// «1/1» says nothing (owner 2026-12-22), over the page or in the pill.
    func test_a_task_alone_is_not_counted() {
        let stepper = PaneStepper()
        stepper.set(PanePlace(icon: "eyes", column: "x", index: 0, count: 1))
        XCTAssertTrue(stepper.isHidden)
        stepper.set(PanePlace(icon: "eyes", column: "x", index: 0, count: 2))
        XCTAssertFalse(stepper.isHidden)
        // The count stands with the column's name (owner 2026-12-22).
        let label = PlaceLabel()
        label.set(PanePlace(icon: "eyes", column: "x", index: 0, count: 1))
        XCTAssertEqual(label.count.stringValue, "")
        label.set(PanePlace(icon: "eyes", column: "x", index: 0, count: 2))
        XCTAssertEqual(label.count.stringValue, "1/2")
        let pill = SubtasksPill()
        pill.show(done: 1, all: 1, folded: true)
        XCTAssertEqual(pill.width(lift: 1), SubtasksPill.height, "the sign alone, in a circle")
        pill.show(done: 1, all: 2, folded: true)
        XCTAssertGreaterThan(pill.width(lift: 1), SubtasksPill.height)
        XCTAssertLessThan(pill.width(lift: 1), pill.width(lift: 0))
    }

    func test_the_subtasks_fold_into_the_pill_and_back() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("task", in: .inProgress)
        let root = store.snapshot(.inProgress)[0]
        for title in ["x", "y"] {
            try store.dispatch([.create(column: .inProgress, after: nil, parent: root.id, title: title)])
        }
        let (pane, window) = pane()
        defer { window.close() }
        pane.show(taskId: root.taskId, column: .inProgress, store: store)
        window.orderBack(nil)
        settle(window)
        let editor = try XCTUnwrap(pane.pageEditor)
        let pill = try XCTUnwrap(find(SubtasksPill.self, in: pane))
        XCTAssertTrue(pill.superview === editor)
        XCTAssertEqual(editor.rows.count, 3)

        pill.press?()
        // Every step of the way it is one and the same view, nearer its goal.
        var ways: [CGFloat] = []
        for _ in 0..<60 where pill.superview === pane && ways.count < 60 {
            ways.append(pane.convert(pill.bounds, from: pill).minY)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        settle(window, 0.4)
        XCTAssertGreaterThan(Set(ways.map { $0.rounded() }).count, 4, "it travels, not jumps")
        XCTAssertTrue(pill.superview === pane)
        XCTAssertEqual(pill.frame.midY, Layout.columnFooterHeight / 2, accuracy: 0.5)
        XCTAssertEqual(pill.frame.minX, Layout.toolbarSpacing, accuracy: 0.5)
        XCTAssertEqual(editor.string, "task")
        XCTAssertEqual(editor.subtaskCount.all, 2)
        XCTAssertNil(editor.layer?.mask)

        // Return in the title makes a subtask: the list opens for it.
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.insertText("\n", replacementRange: editor.selectedRange())
        settle(window, 0.8)
        XCTAssertFalse(SubtasksFold.isOn)
        XCTAssertEqual(editor.rows.count, 4)
        XCTAssertTrue(pill.superview === editor)
        XCTAssertEqual(pill.frame.midY, editor.subtasksLine.midY, accuracy: 0.5)
    }

    /// Turned round halfway, it ends where the last press sent it.
    func test_a_press_in_flight_turns_the_pill_back() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("task", in: .inProgress)
        let root = store.snapshot(.inProgress)[0]
        try store.dispatch([.create(column: .inProgress, after: nil, parent: root.id, title: "x")])
        let (pane, window) = pane()
        defer { window.close() }
        pane.show(taskId: root.taskId, column: .inProgress, store: store)
        window.orderBack(nil)
        settle(window)
        let pill = try XCTUnwrap(find(SubtasksPill.self, in: pane))
        pill.press?()
        settle(window, 0.05)
        pill.press?()
        settle(window, 0.8)
        XCTAssertTrue(pill.superview === pane.pageEditor)
        XCTAssertEqual(pane.pageEditor?.rows.count, 2)
        XCTAssertEqual(pill.lift, 0)
    }

    /// A pull by the name carries a property over its neighbours; a click on
    /// the name does not move it (owner 2026-12-22, as in Notion).
    func test_a_property_is_carried_by_its_name() throws {
        try carry(x: 90)
    }

    /// The sign and the handle before it carry the same (owner 2026-12-23):
    /// the handle hangs 18 pt before the title's words, 14 wide.
    func test_a_property_is_carried_by_its_sign_and_its_handle() throws {
        let handle = Layout.paneTitleStep - 18
        try carry(x: handle + 7)
        try carry(x: handle + 16 + TaskProps.bleed + 8)
    }

    private func carry(x: CGFloat) throws {
        let layout = PropsLayout.shared, saved = layout.items
        defer { layout.items = saved }
        layout.items = PropsLayout.whole([])
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("task", in: .inProgress)
        let (pane, window) = pane()
        defer { window.close() }
        pane.show(taskId: store.snapshot(.inProgress)[0].taskId, column: .inProgress, store: store)
        window.makeKeyAndOrderFront(nil)
        settle(window, 0.3)
        let props = try XCTUnwrap(pane.pageEditor?.props)
        func send(_ type: NSEvent.EventType, row: CGFloat) throws {
            let y = TaskProps.row * (row + 1.5)
            let point = props.convert(NSPoint(x: x, y: props.isFlipped ? y : props.bounds.height - y), to: nil)
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        // A click alone leaves the order as it was.
        try send(.leftMouseDown, row: 2)
        try send(.leftMouseUp, row: 2)
        settle(window, 0.2)
        XCTAssertEqual(layout.items.map(\.kind), PropKind.allCases)
        window.childWindows?.forEach { $0.close() }
        // Column, Due, Time, Created: «Time» goes to the top.
        try send(.leftMouseDown, row: 2)
        for row in [1.8, 1.5, 1, 0.5, 0] as [CGFloat] { try send(.leftMouseDragged, row: row) }
        try send(.leftMouseUp, row: 0)
        settle(window, 0.3)
        XCTAssertEqual(layout.items.map(\.kind), [.time, .parent, .column, .due, .created])
    }
}

/// Key even while the tests run behind other apps: such a window would eat
/// the first click.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

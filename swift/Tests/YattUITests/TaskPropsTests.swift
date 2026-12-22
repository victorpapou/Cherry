import XCTest
import YattUI

@testable import YattApp

final class TaskPropsTests: XCTestCase {
    /// Properties are put in order, hidden and folded for every page, and the
    /// page's room follows (owner 2026-12-22).
    @MainActor
    func test_the_order_and_the_choice_of_properties() {
        let layout = PropsLayout.shared
        let saved = (layout.items, layout.folded)
        defer { (layout.items, layout.folded) = saved }
        layout.items = PropsLayout.whole([])
        layout.folded = false
        var props = TaskProps()
        props.created = "19 дек 2026"
        // No parent: its row is not there, and keeps its slot in the order.
        XCTAssertEqual(layout.visible(props).map(\.kind), [.column, .due, .time, .created])
        layout.move(.time, to: 0, among: layout.visible(props).map(\.kind))
        XCTAssertEqual(layout.items.map(\.kind), [.time, .parent, .column, .due, .created])
        let full = props.height
        layout.edit(.due) { $0.hidden = true }
        XCTAssertEqual(props.height, full - TaskProps.row)
        layout.folded = true
        XCTAssertEqual(props.height, TaskProps.lead + TaskProps.row + TaskProps.tail)
        for kind in PropKind.allCases { layout.edit(kind) { $0.hidden = true } }
        XCTAssertEqual(props.height, 0)
        // A list saved by an older version is made whole.
        XCTAssertEqual(PropsLayout.whole([PropItem(kind: .time), PropItem(kind: .time)]).count, PropKind.allCases.count)
    }

    /// «Создана» is read out of the ULID; time under a minute is not «0».
    @MainActor
    func test_created_and_short_time() {
        XCTAssertEqual(TaskProps.created("01M9SXKWCWZ12CQ92MXS0653B9").map(TaskProps.day.string(from:)), "2026-12-14")
        XCTAssertNil(TaskProps.created("short"))
        XCTAssertEqual(TaskProps.spent(20_000), L10n.Props.underMinute)
        XCTAssertNotEqual(TaskProps.spent(0), L10n.Props.underMinute)
    }
}

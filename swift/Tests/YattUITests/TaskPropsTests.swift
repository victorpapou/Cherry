import XCTest
import YattUI

@testable import YattApp

final class TaskPropsTests: XCTestCase {
    /// Owner 2026-12-21: a little more air between the title and the first property.
    func test_the_title_props_gap() {
        XCTAssertEqual(TaskProps.lead, 22)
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

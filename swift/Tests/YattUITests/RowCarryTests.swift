import XCTest

@testable import YattApp

@MainActor final class RowCarryTests: XCTestCase {
    /// Owner 2026-12-23: a property dragged below the block was cut off.
    func test_a_carried_row_stops_at_the_ends_of_the_block() {
        let shown = Array(PropKind.allCases.prefix(3))
        var last = RowCarry(kind: shown[2], from: 2, way: 0)
        last.pull(500, step: 24, among: shown)
        XCTAssertEqual(last.way, 0)
        var first = RowCarry(kind: shown[0], from: 0, way: 0)
        first.pull(-500, step: 24, among: shown)
        XCTAssertEqual(first.way, 0)
    }
}

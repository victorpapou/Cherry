import XCTest
@testable import YattApp

/// The picked icon swelled instead of hopping as in the Dock (owner 2026-12-23).
@MainActor final class IconHopTests: XCTestCase {
    func testHopsTwiceTheSecondLowerAndLands() {
        let heights = (0...120).map { IconTile.lift(after: Double($0) / 120) }
        let tops = (1..<120).filter { heights[$0] > heights[$0 - 1] && heights[$0] >= heights[$0 + 1] }
        XCTAssertEqual(tops.count, 2)
        XCTAssertGreaterThan(heights[tops[0]], heights[tops[1]] * 2)
        // The plate is 40 pt in a 56 pt picture: it stays inside.
        XCTAssertLessThan(heights.max()!, 8)
        XCTAssertGreaterThanOrEqual(heights.min()!, 0)
        XCTAssertEqual(heights.first, 0)
        XCTAssertEqual(heights.last, 0)
    }
}

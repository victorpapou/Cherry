import XCTest

@testable import YattApp

final class CapsulePlaceTests: XCTestCase {
    func testFreeRowKeepsTheCapsuleInTheMiddle() {
        let place = NoteFind.span(width: 360, centre: 600, room: 8 ... 1192, taken: [1000 ... 1190], gap: 8)
        XCTAssertEqual(place.x, 420)
        XCTAssertEqual(place.width, 360)
    }

    /// The capsule lay over the panel's button at the bottom.
    func testAButtonInTheMiddlePushesTheCapsuleAside() {
        let place = NoteFind.span(width: 360, centre: 600, room: 8 ... 1192, taken: [690 ... 730, 1000 ... 1190], gap: 8)
        XCTAssertEqual(place.x + place.width, 682)
        XCTAssertEqual(place.width, 360)
    }

    func testNarrowRowNarrowsTheCapsule() {
        let place = NoteFind.span(width: 360, centre: 400, room: 8 ... 792, taken: [300 ... 340, 640 ... 790], gap: 8)
        XCTAssertEqual(place.x, 348)
        XCTAssertEqual(place.width, 284)
    }
}

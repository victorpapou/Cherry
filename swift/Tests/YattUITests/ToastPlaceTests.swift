import AppKit
import XCTest

@testable import YattApp

@MainActor
final class ToastPlaceTests: XCTestCase {
    /// The toast hung over the board even with the bottom row's centre free.
    func testFreeCentreKeepsTheToastInTheRow() {
        let timer = NSRect(x: 700, y: 556, width: 90, height: 36)
        XCTAssertEqual(FooterSlot.bottom(592, width: 240, centerX: 400, over: [timer], gap: 6), 592)
    }

    /// A toast must not lie on what holds the centre.
    func testTakenCentreLiftsTheToastOverIt() {
        let timer = NSRect(x: 450, y: 556, width: 90, height: 36)
        XCTAssertEqual(FooterSlot.bottom(592, width: 240, centerX: 400, over: [timer], gap: 6), 550)
    }
}

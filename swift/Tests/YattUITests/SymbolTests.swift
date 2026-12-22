import AppKit
import XCTest

@testable import YattUI

final class SymbolTests: XCTestCase {
    /// Owner 2026-12-23: the handle is six dots; the system has no such sign.
    func test_the_drag_handle_is_in_the_resources() {
        XCTAssertNotNil(Symbols.bundle.image(forResource: Symbols.drag))
    }
}

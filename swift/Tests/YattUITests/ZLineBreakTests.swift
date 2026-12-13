import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class ZLineBreakTests: XCTestCase {
    func test_a_title_keeps_its_line_break_and_a_search_finds_a_subtask() throws {
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("a", in: .inProgress)
        let a = store.snapshot(.inProgress)[0]
        try store.dispatch([.rename(id: a.id, title: "раз\u{2028}два")])
        try store.dispatch([.create(column: .inProgress, after: nil, parent: a.id, title: "глубоко")])
        SharedBoardFixture.create("b", in: .inProgress)
        let rows = store.snapshot(.inProgress)
        XCTAssertTrue(rows.contains { $0.title == "раз\u{2028}два" })
        XCTAssertEqual(TaskFilter.visible(rows, text: "глуб").map(\.title), ["раз\u{2028}два", "глубоко"])
    }
}

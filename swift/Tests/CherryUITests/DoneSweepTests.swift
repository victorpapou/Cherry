import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp

@MainActor
final class DoneSweepTests: XCTestCase {
    func test_the_ticked_go_to_done_in_order_as_one_undo() throws {
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        let store = SharedBoardFixture.store
        for title in ["a", "open", "b"] { SharedBoardFixture.create(title, in: .inProgress) }
        SharedBoardFixture.create("old", in: .done)
        for row in store.snapshot(.inProgress) where row.title != "open" {
            try store.dispatch([.toggle(id: row.id)])
            // Auto-move may have taken it already: bring it back, still ticked.
            if let moved = store.snapshot(.done).first(where: { $0.taskId == row.taskId }) {
                try store.dispatch([.move(ids: [moved.id], to: .inProgress, after: nil)])
            }
        }
        store.reloadAll()
        let picked = DoneSweep.pick(store.snapshot(.inProgress))
        XCTAssertEqual(picked.roots.count, 2)
        let titles = store.snapshot(.inProgress).filter(\.done).map(\.title)
        try store.dispatch([.move(ids: picked.roots, to: .done, after: nil)])
        XCTAssertEqual(store.snapshot(.inProgress).map(\.title), ["open"])
        XCTAssertEqual(store.snapshot(.done).map(\.title), ["old"] + titles)
        try store.dispatch([.undo])
        XCTAssertEqual(store.snapshot(.inProgress).count, 3)
    }
}

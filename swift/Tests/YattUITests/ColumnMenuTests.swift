import AppKit
import Testing
@testable import YattApp

/// The header menu kept the checkmark of the moment it was built, so a new
/// «ticked go here» column looked as if it had not taken.
@MainActor
@Suite(.serialized)
struct ColumnMenuTests {
    @Test func theCheckmarkFollowsTheChosenColumn() throws {
        let store = SharedBoardFixture.store
        let columns = store.columns
        let before = try #require(columns.first { $0.done }).id
        let other = try #require(columns.first { !$0.done }).id
        let owner = ColumnMenu(store: store)
        let old = owner.menu(for: before)
        let new = owner.menu(for: other)

        try store.setDoneColumn(other)
        defer { try? store.setDoneColumn(before) }
        owner.menuNeedsUpdate(old)
        owner.menuNeedsUpdate(new)

        // The item after «Icon» is the target of ticked tasks.
        #expect(old.items[2].state == .off)
        #expect(new.items[2].state == .on)
    }
}

import Foundation
import YattFFIBindings

@testable import CherryApp

/// The FFI `Core` is a per-process singleton («core already open»), so every
/// integration test class shares one `BoardStore` on one temporary data
/// directory. Each test cleans the board in `tearDown`.
@MainActor
enum SharedBoardFixture {
    private static var _store: BoardStore?

    static var store: BoardStore {
        if let _store { return _store }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CherrySharedBoard-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let core = try! Core.open(dataDir: directory.path, listener: CoreListenerBridge())
        let store = BoardStore(core: core)
        _store = store
        return store
    }

    /// Lets the one board go: for a test that opens a folder of its own.
    static func release() {
        _store?.core.close()
        _store = nil
    }

    /// Deletes every task in every column.
    static func clearBoard() {
        for column in ColumnId.all {
            // Deleting a parent lifts its subtasks to the top: repeat until empty.
            for _ in 0..<8 {
                store.reloadAll()
                let rows = store.snapshot(column).filter { $0.depth == 0 }
                if rows.isEmpty { break }
                try? store.dispatch([.delete(ids: rows.map(\.id))])
            }
            store.reloadAll()
        }
    }

    /// Creates a task at the bottom of the column (explicit anchor), so test
    /// seeds read in creation order. (`Create{after: nil}` now prepends —
    /// the Backlog placeholder rule — which is not what the seeds want.)
    static func create(_ title: String, in column: ColumnId = .backlog) {
        let last = store.snapshot(column).last?.id
        try? store.dispatch([
            .create(column: column, after: last, parent: nil, title: title)
        ])
    }
}

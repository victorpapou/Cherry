import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// Owner 2026-12-19: a list item holding one very long word left its marker
/// alone on the first line — the word must start beside it and break.
@MainActor
final class PageWrapTests: XCTestCase {
    func test_a_long_word_starts_beside_its_marker() throws {
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        SharedBoardFixture.create("task", in: .inProgress)
        let store = SharedBoardFixture.store
        let root = store.snapshot(.inProgress)[0]
        let word = String(repeating: "цйуавыаф", count: 20)
        for prefix in ["- ", "  - ", "1. ", "- [ ] ", ""] {
            try store.dispatch([.setPageContent(id: root.id, items: [PageItem(block: "", text: prefix + word)])])
            let body = PageBodyTextView.make(store: store, taskId: root.taskId)
            body.setFrameSize(NSSize(width: 300, height: 200))
            body.textContainer?.size = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
            body.reload()
            let manager = try XCTUnwrap(body.textLayoutManager)
            manager.ensureLayout(for: manager.documentRange)
            let fragment = try XCTUnwrap(manager.textLayoutFragment(for: manager.documentRange.location))
            let first = try XCTUnwrap(fragment.textLineFragments.first)
            XCTAssertGreaterThan(fragment.textLineFragments.count, 1, prefix)
            XCTAssertGreaterThan(first.characterRange.length, 10, "«\(prefix)»: \(first.characterRange)")
        }
    }
}

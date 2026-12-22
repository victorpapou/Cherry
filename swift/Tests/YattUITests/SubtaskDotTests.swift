import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp
@testable import YattUI

@MainActor final class SubtaskDotTests: XCTestCase {
    /// Owner 2026-12-23: the page's dot was lost on the pane's grey; it is to
    /// blend with what is under it.
    func test_the_page_dot_blends_with_its_ground() throws {
        _ = NSApplication.shared
        SharedBoardFixture.clearBoard()
        let old = UserDefaults.standard.string(forKey: TreeStyle.key)
        UserDefaults.standard.set("dots", forKey: TreeStyle.key)
        defer {
            UserDefaults.standard.set(old, forKey: TreeStyle.key)
            SharedBoardFixture.clearBoard()
        }
        let store = SharedBoardFixture.store
        SharedBoardFixture.create("parent", in: .inProgress)
        let row = store.snapshot(.inProgress)[0]
        try store.dispatch([.create(column: .inProgress, after: nil, parent: row.id, title: "child")])
        let pane = DetailPaneView()
        pane.frame = NSRect(x: 0, y: 0, width: 420, height: 500)
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = pane
        pane.show(taskId: row.taskId, column: .inProgress, store: store)
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        pane.display()
        func layers(_ view: NSView) -> [CALayer] {
            (view.layer?.sublayers ?? []).filter { $0.compositingFilter != nil && $0.frame.size == CGSize(width: 4, height: 4) }
                + view.subviews.flatMap(layers)
        }
        XCTAssertEqual(layers(pane).count, 1)
    }
}

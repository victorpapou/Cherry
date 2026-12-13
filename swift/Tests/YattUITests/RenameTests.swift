import AppKit
import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class RenameTests: XCTestCase {
    func test_the_name_is_edited_in_place_and_committed_by_return() throws {
        _ = NSApplication.shared
        let view = ColumnView(column: .inProgress, store: SharedBoardFixture.store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        var renamed: String?
        view.onRename = { renamed = $0 }
        view.editTitle()
        let text = try XCTUnwrap(view.titleEdit?.currentEditor() as? NSTextView)
        XCTAssertGreaterThan(view.titleEdit!.frame.width, 100)
        text.insertText("Новое", replacementRange: text.selectedRange())
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.titleEdit?.stringValue, "Новое")
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(renamed, "Новое")
        XCTAssertNil(view.titleEdit)
    }
}

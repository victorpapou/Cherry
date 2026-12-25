import AppKit
import XCTest
import YattFFIBindings
import CherryUI

@testable import CherryApp

/// A table in the note: lies where the text holds its place, saves its cells,
/// survives typing around it and comes back on undo.
@MainActor
final class NoteTableTests: XCTestCase {
    func test_numberInABulletMakesItNumbered() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let note = PageBodyTextView.make(store: store, taskId: store.snapshot(.backlog)[0].taskId)
        note.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        for character in "- 1. x" { note.insertText(String(character), replacementRange: note.selectedRange()) }
        XCTAssertEqual(note.string, "1. x")
    }

    func test_anyMarkerTurnsIntoAnyOther() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()
        window.makeFirstResponder(note)
        func type(_ text: String) {
            for character in text { note.insertText(String(character), replacementRange: note.selectedRange()) }
        }
        let kinds = [("- ", "- "), ("1. ", "1. "), ("[] ", "- [ ] "), ("## ", "## ")]
        for (from, _) in kinds {
            for (to, stored) in kinds where from != to {
                note.setSelectedRange(NSRange(location: 0, length: (note.string as NSString).length))
                note.insertText("", replacementRange: note.selectedRange())
                type(from)
                type(to)
                type("a")
                XCTAssertEqual(PageLists.markdown(note.attributedString()), stored + "a", from + "→ " + to)
            }
        }
    }

    func test_nestedNumbersCountAnew() {
        let text = NSMutableAttributedString(string: "1. a\n\t2. b\n\t3. c\n5. d")
        PageLists.renumber(text, caret: 0)
        XCTAssertEqual(text.string, "1. a\n\t1. b\n\t2. c\n2. d")
    }

    func test_tableCellsSaveAndUndo() throws {
        XCTAssertEqual(TableMarkdown.cells(TableMarkdown.text([["a|b", ""], ["\\", "x"]])), [["a|b", ""], ["\\", "x"]])
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()

        note.insertText("до\n|a|b|", replacementRange: note.selectedRange())
        note.insertNewline(nil)
        var page = store.core.page(id: row.id)
        XCTAssertEqual(page.map(\.kind), ["paragraph", "table"])
        let table = try XCTUnwrap(note.subviews.compactMap { $0 as? TableView }.first)
        XCTAssertEqual(table.frame.size, NSSize(width: 420, height: 108))
        XCTAssertGreaterThan(table.frame.minY, 0)

        let fields = table.subviews.compactMap { $0 as? TableView.Cell }
        fields[2].string = "один"
        table.commit()
        page = store.core.page(id: row.id)
        XCTAssertEqual(TableMarkdown.cells(page[1].text), [["a", "b"], ["один", ""]])

        // The arrows walk the cells and leave the table.
        table.focus(row: 0, column: 0)
        let move = { (selector: Selector) in (window.firstResponder as? NSTextView)?.doCommand(by: selector) }
        move(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual((window.firstResponder as? TableView.Cell)?.row, 1)
        table.focus(row: 1, column: 0)
        move(#selector(NSResponder.moveRight(_:)))
        XCTAssertEqual((window.firstResponder as? TableView.Cell)?.column, 1)
        move(#selector(NSResponder.moveUp(_:)))
        move(#selector(NSResponder.moveUp(_:)))
        XCTAssertTrue(window.firstResponder === note)

        // ↩ in the last row adds one.
        table.focus(row: 1, column: 0)
        move(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual((window.firstResponder as? TableView.Cell)?.row, 2)

        // A run over cells is copied and deleted as one.
        table.focus(row: 0, column: 0)
        table.select(from: (cell: 0, at: 0), to: (cell: 2, at: 2))
        XCTAssertEqual(table.pickedText, "a\tb\nод")
        table.clearSelection()
        table.select(from: (cell: 2, at: 2), to: (cell: 3, at: 0))
        XCTAssertEqual(table.pickedText, "ин\t")
        table.clearSelection()
        move(#selector(NSResponder.cancelOperation(_:)))
        window.makeFirstResponder(note)

        // A long cell wraps and makes its row taller.
        let long = [["a", "b"], [String(repeating: "слово ", count: 20), "1 200 ₽"]]
        XCTAssertGreaterThan(TableMetrics.heights(long, width: 420)[1], 40)
        XCTAssertTrue(TableMetrics.isNumeric(long, column: 1))
        XCTAssertFalse(TableMetrics.isNumeric(long, column: 0))

        note.insertText("после", replacementRange: NSRange(location: note.string.utf16.count, length: 0))
        note.flush()
        XCTAssertEqual(store.core.page(id: row.id).map(\.kind), ["paragraph", "table", "paragraph"])

        try store.dispatch([.undo])
        try store.dispatch([.undo])
        try store.dispatch([.undo])
        note.reload()
        XCTAssertEqual(TableMarkdown.cells(store.core.page(id: row.id)[1].text), [["a", "b"], ["", ""]])
        XCTAssertEqual(table.rows, [["a", "b"], ["", ""]])

        if let out = ProcessInfo.processInfo.environment["TABLE_SHOT"] {
            table.subviews.compactMap { $0 as? TableView.Cell }[2].string = "Значение"
            for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: look)
                window.backgroundColor = .windowBackgroundColor
                let view = window.contentView!
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "\(out)-\(name).png"))
            }
        }
    }
}

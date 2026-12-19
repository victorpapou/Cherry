import AppKit
import XCTest
import YattFFIBindings
import YattUI

@testable import YattApp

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

    func test_lineUnderBlockWidthsAndMoves() throws {
        XCTAssertEqual(TableMarkdown.widths(TableMarkdown.text([["a", "b"]], widths: [0.3, 0.7]))?.map { Int($0 * 100) }, [30, 70])
        XCTAssertNil(TableMarkdown.widths(TableMarkdown.text([["a", "b"]])))
        XCTAssertEqual(TableMarkdown.cells(TableMarkdown.text([["a\nb"]])), [["a\nb"]])

        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        try store.dispatch([.addTable(id: row.id, markdown: "| a | b |\n| --- | --- |\n| 1 | 2 |")])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()
        // A line under the table, not stored while empty.
        XCTAssertEqual(note.string.utf16.count, 2)
        window.makeFirstResponder(note)
        note.setSelectedRange(NSRange(location: 2, length: 0))
        note.deleteBackward(nil)
        XCTAssertTrue(window.firstResponder is TableView.Cell)
        XCTAssertEqual(store.core.page(id: row.id).map(\.kind), ["table"])

        let table = try XCTUnwrap(note.subviews.compactMap { $0 as? TableView }.first)
        table.move(column: true, from: 0, to: 2)
        table.move(column: false, from: 1, to: 0)
        XCTAssertEqual(table.rows, [["2", "1"], ["b", "a"]])
        XCTAssertEqual(TableMarkdown.cells(store.core.page(id: row.id)[0].text), table.rows)

        // Selecting in one place lets the other go.
        window.makeFirstResponder(note)
        note.setSelectedRange(NSRange(location: 0, length: 2))
        table.focus(row: 0, column: 0)
        XCTAssertEqual(note.selectedRange().length, 0)
    }

    func test_slashMenuMakesBlocks() throws {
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
            for character in text {
                note.insertText(String(character), replacementRange: note.selectedRange())
            }
        }
        let enter = { note.doCommand(by: #selector(NSResponder.insertNewline(_:))) }

        type("/h2")
        XCTAssertEqual(note.slashMenu.shown, [.subheading])
        enter()
        type("Head")
        enter()
        type("/div")
        enter()
        type("# One")
        enter()
        type("end")
        note.flush()
        XCTAssertFalse(note.slashMenu.isOpen)
        let stored = "## Head\n---\n# One\nend"
        XCTAssertEqual(store.core.page(id: row.id).map(\.text), [stored])
        note.reload()
        XCTAssertEqual(PageLists.markdown(note.attributedString()), stored)

        note.setSelectedRange(NSRange(location: (note.string as NSString).length, length: 0))
        enter()
        type("/")
        XCTAssertEqual(note.slashMenu.shown, SlashBlock.allCases)
        note.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(note.slashMenu.isOpen)
    }

    func test_caretStandsWhereWordsStart() throws {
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
        // An empty item: the caret stands where a subtask's words start.
        for marker in ["- ", "1. ", "[] "] {
            note.setSelectedRange(NSRange(location: 0, length: (note.string as NSString).length))
            note.insertText("", replacementRange: note.selectedRange())
            for character in marker { note.insertText(String(character), replacementRange: note.selectedRange()) }
            let caret = note.firstRect(forCharacterRange: note.selectedRange(), actualRange: nil)
            let x = note.convert(window.convertFromScreen(caret), from: nil).minX
            XCTAssertEqual(x, PageLists.indentStep, accuracy: 0.5, marker)
        }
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

    func test_chipLineIsAsTallAsAnyLine() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        try store.dispatch([.setPageContent(id: row.id, items: [
            PageItem(block: "", text: "раз\n- https://example.com и текст\nдва\nтри"),
        ])])
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        note.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
        note.reload()
        let manager = try XCTUnwrap(note.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        var lines: [CGFloat] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) {
            lines.append($0.textLineFragments[0].typographicBounds.height)
            return true
        }
        XCTAssertEqual(lines, Array(repeating: Typography.taskLineHeight, count: 4))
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

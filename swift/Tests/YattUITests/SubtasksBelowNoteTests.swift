import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// Owner 2026-12-22: the subtasks stood between the title and the note; they
/// go under the note.
@MainActor
final class SubtasksBelowNoteTests: XCTestCase {
    func test_the_subtasks_stand_under_the_note() throws {
        SharedBoardFixture.clearBoard()
        defer { SharedBoardFixture.clearBoard() }
        SharedBoardFixture.create("Продумать блок установки: DMG и терминал", in: .inProgress)
        let store = SharedBoardFixture.store
        func root() -> TaskRow { store.snapshot(.inProgress)[0] }
        try store.dispatch([.setPageContent(id: root().id, items: [PageItem(
            block: "",
            text: "Сейчас под кнопкой два пути, и сайт их не объясняет.\nТерминал — одна команда curl."
        )])])
        var after: String?
        for title in ["Написать гайд", "Проверить install.sh на macOS 14", "Проверить на чистом Mac"] {
            try store.dispatch([.create(column: .inProgress, after: after, parent: root().id, title: title)])
            after = store.snapshot(.inProgress).last { $0.title == title }?.id
        }
        try store.dispatch([.toggle(id: store.snapshot(.inProgress)[1].id)])
        let pane = DetailPaneView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 520),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView = pane
        func settle() {
            pane.show(taskId: root().taskId, column: .inProgress, store: store)
            for _ in 0..<4 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
        }
        settle()
        let editor = try XCTUnwrap(pane.pageEditor)
        let body = try XCTUnwrap(pane.bodyEditor)
        func noteBottom() -> CGFloat { body.convert(body.bounds, to: editor).maxY }
        func top(of row: Int) throws -> CGFloat {
            let range = try XCTUnwrap(editor.titleRange(row))
            let rect = editor.firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
            return editor.convert(window.convertFromScreen(rect), from: nil).minY
        }
        XCTAssertGreaterThan(body.convert(body.bounds, to: editor).minY, try top(of: 0))
        XCTAssertGreaterThan(try top(of: 1), noteBottom() + 40)

        if let folder = ProcessInfo.processInfo.environment["CHERRY_SHOTS"] {
            for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: look)
                pane.wantsLayer = true
                window.backgroundColor = .windowBackgroundColor
                settle()
                window.appearance?.performAsCurrentDrawingAppearance {
                    pane.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                }
                let rep = pane.bitmapImageRepForCachingDisplay(in: pane.bounds)!
                pane.cacheDisplay(in: pane.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "\(folder)/pane-\(name).png"))
            }
        }

        // ↓ leaves the title for the note, ↓ from its end reaches the first
        // subtask, and ↑ comes back the same way.
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: NSMaxRange(editor.titleRange(0)!), length: 0))
        editor.moveDown(nil)
        XCTAssertTrue(window.firstResponder === body)
        body.setSelectedRange(NSRange(location: (body.string as NSString).length, length: 0))
        body.moveDown(nil)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.caretRow, 1)
        editor.setSelectedRange(NSRange(location: editor.titleRange(1)!.location, length: 0))
        editor.moveUp(nil)
        XCTAssertTrue(window.firstResponder === body)

        // «+» adds a subtask at the end.
        editor.addSubtask()
        XCTAssertEqual(editor.rows.count, 5)
        XCTAssertEqual(editor.rows.last?.title, "")
        XCTAssertEqual(editor.rows.last?.depth, 1)
        XCTAssertEqual(editor.caretRow, 4)

        // A longer note pushes the subtasks down.
        let before = try top(of: 1)
        window.makeFirstResponder(body)
        body.setSelectedRange(NSRange(location: (body.string as NSString).length, length: 0))
        body.insertText("\n\n\n\nещё", replacementRange: body.selectedRange())
        for _ in 0..<3 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertGreaterThan(try top(of: 1), before + 40)
    }
}

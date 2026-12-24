import AppKit
import XCTest
import YattUI
@testable import YattApp

/// No cursor beside a picture or a video in its line.
@MainActor
final class MediaCaretTests: XCTestCase {
    private func png() throws -> URL {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("caret-\(UUID()).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    func test_the_cursor_steps_over_a_picture_and_typing_keeps_it() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        try store.dispatch([.addImage(id: row.id, path: png().path)])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()
        // Words above and below the picture.
        note.setSelectedRange(NSRange(location: 0, length: 0))
        note.insertText("top", replacementRange: note.selectedRange())
        func text() -> NSString { note.string as NSString }
        let picture = text().range(of: "\u{FFFC}").location
        XCTAssertEqual(picture, 4, "typed above it on a line of its own: \(note.string.debugDescription)")
        note.setSelectedRange(NSRange(location: text().length, length: 0))
        note.insertText("low", replacementRange: note.selectedRange())

        for from in [0, picture - 1, text().length] {
            for to in [picture, picture + 1] {
                note.setSelectedRange(NSRange(location: from, length: 0))
                note.setSelectedRange(NSRange(location: to, length: 0))
                let at = note.selectedRange().location
                XCTAssertTrue(at == picture - 1 || at == picture + 2, "\(from)→\(to) stands at \(at)")
                XCTAssertEqual(at, from < picture ? picture + 2 : picture - 1)
            }
        }
        // Arrows go across it in one press.
        note.setSelectedRange(NSRange(location: picture - 1, length: 0))
        note.moveRight(nil)
        XCTAssertEqual(note.selectedRange().location, picture + 2)
        note.moveLeft(nil)
        XCTAssertEqual(note.selectedRange().location, picture - 1)
        // ⌫ under it picks it; a second ⌫ takes it away whole.
        note.setSelectedRange(NSRange(location: picture + 2, length: 0))
        note.deleteBackward(nil)
        XCTAssertEqual(note.selectedRange(), NSRange(location: picture, length: 1))
        XCTAssertTrue(note.string.hasSuffix("low"))
        note.deleteBackward(nil)
        XCTAssertFalse(note.string.contains("\u{FFFC}"))
        XCTAssertTrue(note.string.hasPrefix("top"))
    }
}

import AppKit
import XCTest
import YattFFIBindings

@testable import CherryApp

/// ⌘V with only a picture on the pasteboard: «Вставить» is live in a column
/// and the picture lands on the task under the caret.
@MainActor
final class PasteImageTests: XCTestCase {
    override func setUp() { Clipboard.board = NSPasteboard(name: .init("cherry.tests")) }

    func test_picturePastesIntoTheRow() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "row")])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let editor = ColumnTextView(column: .backlog, store: store)
        window.contentView!.addSubview(editor)
        editor.frame = window.contentView!.bounds
        editor.apply(rows: editor.fetchRows())
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "row").location, length: 0))

        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let pasteboard = Clipboard.board
        let before = pasteboard.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
            pasteboard.clearContents()
            pasteboard.writeObjects(before.map { entries in
                let item = NSPasteboardItem()
                entries.forEach { item.setData($0.1, forType: $0.0) }
                return item
            })
        }
        pasteboard.clearContents()
        pasteboard.setData(bitmap.representation(using: .png, properties: [:])!, forType: .png)

        let item = NSMenuItem(title: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        XCTAssertTrue(editor.validateMenuItem(item))
        editor.paste(nil)
        XCTAssertEqual(store.snapshot(.backlog)[0].images.count, 1)
    }
}

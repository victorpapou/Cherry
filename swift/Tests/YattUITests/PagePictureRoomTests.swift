import AppKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// The pane's subtasks keep room for the last one's pictures, so the note
/// below does not run under them.
@MainActor
final class PagePictureRoomTests: XCTestCase {
    func test_lastSubtaskPicturesAreInsideThePage() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "page")])
        let root = store.snapshot(.backlog)[0].id
        try store.dispatch([.create(column: .backlog, after: nil, parent: root, title: "sub")])
        let sub = store.snapshot(.backlog)[1].id

        let editor = ColumnTextView(column: .backlog, store: store, pageTaskId: store.snapshot(.backlog)[0].taskId)
        editor.apply(rows: editor.fetchRows())
        editor.updateSize(width: 320, viewportHeight: 1)
        let bare = editor.frame.height

        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("room.png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        try store.dispatch([.addImage(id: sub, path: url.path)])
        editor.apply(rows: editor.fetchRows())
        editor.updateSize(width: 320, viewportHeight: 1)
        let images = store.snapshot(.backlog)[1].images
        XCTAssertEqual(editor.frame.height, bare + TaskImages.blockHeight(images), accuracy: 1.5)
    }
}

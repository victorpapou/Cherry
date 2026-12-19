import AppKit
import AVFoundation
import AVKit
import XCTest
import YattFFIBindings

@testable import YattApp

/// The note takes videos, keeps a tall picture from being huge and holds the
/// width the person gave it.
@MainActor
final class NoteMediaTests: XCTestCase {
    private func png(_ width: Int, _ height: Int) throws -> URL {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    private func movie() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
        let frame = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        memset(CVPixelBufferGetBaseAddress(frame), 0x80, CVPixelBufferGetDataSize(frame))
        CVPixelBufferUnlockBaseAddress(frame, [])
        XCTAssertTrue(adaptor.append(frame, withPresentationTime: .zero))
        input.markAsFinished()
        let done = expectation(description: "written")
        writer.finishWriting { done.fulfill() }
        wait(for: [done], timeout: 10)
        return url
    }

    func test_videoTallPictureAndWidth() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        try store.dispatch([.addImage(id: row.id, path: png(100, 2000).path)])
        try store.dispatch([.addImage(id: row.id, path: movie().path)])
        let page = store.core.page(id: row.id)
        XCTAssertEqual(page.map(\.kind), ["image", "video"])
        XCTAssertNotNil(TaskImages.thumbnail(page[1].path))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()
        let tall = try XCTUnwrap(note.pictureRect(for: page[0].path))
        XCTAssertEqual(tall.height, 360, accuracy: 1)
        let video = try XCTUnwrap(note.pictureRect(for: page[1].path))
        XCTAssertEqual(video.width, 420, accuracy: 1)

        // A width from the store (undo, the other window) lands in place.
        try store.dispatch([.setMediaWidth(id: row.id, block: page[1].id, width: 200)])
        note.reload()
        let narrow = try XCTUnwrap(note.pictureRect(for: page[1].path))
        XCTAssertEqual(narrow.width, 200, accuracy: 1)
        XCTAssertEqual(narrow.height, 112, accuracy: 1)
        XCTAssertEqual(narrow.minX, tall.minX)

        // A pull on the right edge sets the width, a click plays the video.
        func event(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: note.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            )!
        }
        let edge = NSPoint(x: narrow.maxX - 6, y: narrow.midY)
        NSApp.postEvent(event(.leftMouseDragged, NSPoint(x: edge.x + 100, y: edge.y)), atStart: false)
        NSApp.postEvent(event(.leftMouseUp, NSPoint(x: edge.x + 100, y: edge.y)), atStart: false)
        note.mouseDown(with: event(.leftMouseDown, edge))
        // 200 + 100 lands on the nearest step.
        XCTAssertEqual(store.core.page(id: row.id)[1].width, 288)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(try XCTUnwrap(note.pictureRect(for: page[1].path)).width, 288, accuracy: 1)
        // A double click on the edge gives back its own size.
        note.mouseDown(with: event(.leftMouseDown, NSPoint(x: 282, y: edge.y + 20), clicks: 2))
        XCTAssertEqual(store.core.page(id: row.id)[1].width, 0)
        let full = try XCTUnwrap(note.pictureRect(for: page[1].path))
        let middle = NSPoint(x: full.midX, y: full.midY)
        NSApp.postEvent(event(.leftMouseUp, middle), atStart: false)
        note.mouseDown(with: event(.leftMouseDown, middle))
        XCTAssertEqual(note.subviews.filter { $0 is AVPlayerView }.map(\.frame), [full])
        // Deleting the block takes the player with it.
        note.setSelectedRange(NSRange(location: (note.string as NSString).length - 2, length: 1))
        note.deleteBackward(nil)
        XCTAssertTrue(note.subviews.filter { $0 is AVPlayerView }.isEmpty)
        note.flush()
        XCTAssertEqual(store.core.page(id: row.id).map(\.kind).filter { $0 == "video" }, [])
        try store.dispatch([.undo])
        note.reload()
        XCTAssertNotNil(note.pictureRect(for: page[1].path))

        // An agent takes a link and a video out of the note.
        let tools = AgentTools(store: store)
        _ = try tools.call("append_note", ["id": row.taskId, "markdown": "see\nhttps://a.example/x.mp4"])
        _ = try tools.call("edit_note", ["id": row.taskId, "old_text": "https://a.example/x.mp4"])
        XCTAssertEqual(store.core.page(id: row.id).last?.text, "see")
        let clip = try XCTUnwrap(store.core.page(id: row.id).first { $0.kind == "video" })
        let line = "![\(clip.name)](../attachments/\((clip.path as NSString).lastPathComponent))"
        _ = try tools.call("edit_note", ["id": row.taskId, "old_text": line])
        XCTAssertFalse(store.core.page(id: row.id).contains { $0.kind == "video" })
        XCTAssertThrowsError(try tools.call("edit_note", ["id": row.taskId, "old_text": "absent"]))
        note.reload()

        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            window.contentView!.wantsLayer = true
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                window.contentView!.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            if let out = ProcessInfo.processInfo.environment["YATT_MEDIA_SHOTS"],
               let bitmap = window.contentView!.bitmapImageRepForCachingDisplay(in: window.contentView!.bounds)
            {
                window.contentView!.cacheDisplay(in: window.contentView!.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "\(out)/media-\(name).png"))
            }
        }
    }
}

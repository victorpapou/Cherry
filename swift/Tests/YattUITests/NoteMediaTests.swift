import AppKit
import AVFoundation
import AVKit
import XCTest
import YattFFIBindings
import YattUI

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

        // A cursor against a picture or a video draws no caret (it is ringed
        // instead); anywhere else the caret is the text colour.
        let text = note.string as NSString
        let positions = (0...text.length).map { NSRange(location: $0, length: 0) }
        var hidden = 0
        for range in positions {
            note.setSelectedRange(range)
            if note.insertionPointColor == .clear { hidden += 1 }
        }
        XCTAssertGreaterThanOrEqual(hidden, 2, "before and after a picture")
        note.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertEqual(note.insertionPointColor, .clear, "the picture itself is picked")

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
        let film = try movie().path
        let at = CGPoint(x: 10, y: 5)
        let mid = TaskImages.frames([film], at: at)[0].rect
        var drift: [Double] = []
        for step in 0...20 {
            let up = CGFloat(step) / 20
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let image = NSImage(size: NSSize(width: 80, height: 50), flipped: true) { _ in
                NSColor.black.setFill(); NSRect(x: 0, y: 0, width: 80, height: 50).fill()
                TaskImages.draw(paths: [film], at: at, background: .black, lift: [film: up], in: NSGraphicsContext.current!.cgContext)
                return true
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 160, height: 100))
            NSGraphicsContext.restoreGraphicsState()
            var sx = 0.0, sy = 0.0, n = 0.0
            let cx = Int(mid.midX * 2), cy = Int(mid.midY * 2)
            for x in (cx - 14)...(cx + 14) { for y in (cy - 14)...(cy + 14) {
                let v = Double(rep.colorAt(x: x, y: y)!.redComponent)
                let w = max(0, v - 0.55)
                sx += w * (Double(x) + 0.5); sy += w * (Double(y) + 0.5); n += w
            } }
            let scale = 1 + 0.05 * Double(up)
            drift.append((sx / n - Double(mid.midX) * 2) / scale)
            drift.append((sy / n - Double(mid.midY) * 2) / scale)
        }
        for axis in 0...1 {
            let values = stride(from: axis, to: drift.count, by: 2).map { drift[$0] }
            XCTAssertLessThan(values.max()! - values.min()!, 0.4, "the play sign hops while the picture grows")
        }
        func buttons(_ view: NSView) -> [GlassButton] {
            view.subviews.flatMap { [$0 as? GlassButton].compactMap { $0 } + buttons($0) }
        }
        func sliders(_ view: NSView) -> [NSSlider] {
            view.subviews.flatMap { ($0 as? NSSlider).map { [$0] } ?? sliders($0) }
        }
        func innerButton(_ view: NSView) -> NSButton? {
            (view as? NSButton) ?? view.subviews.lazy.compactMap { innerButton($0) }.first
        }
        // The click lands inside the glass: its own button fires the action.
        func press(_ glass: GlassButton) throws {
            let hit = note.hitTest(note.superview!.convert(middle, from: note))
            XCTAssertTrue(hit.map { $0 === glass || $0.isDescendant(of: glass) } == true)
            try XCTUnwrap(innerButton(glass)).performClick(nil)
        }
        let button = try XCTUnwrap(buttons(note).first)
        XCTAssertEqual(button.frame.width, 36)
        XCTAssertEqual(Layout.playButtonSide, 20)
        XCTAssertEqual(TaskImages.playGlass().frame.width, 20)
        try press(button)
        XCTAssertEqual(note.subviews.compactMap { $0 as? NotePlayer }.map(\.frame), [full])
        // The own player floats its controls over the video: play, mute,
        // speed, full screen, and a white-tracked slider.
        let player = try XCTUnwrap(note.subviews.compactMap { $0 as? NotePlayer }.first)
        // The pressed glass stays as the centre control exactly as it was:
        // the same 36 pt preview button, no shrink.
        let center = button
        XCTAssertTrue(center.superview === player)
        XCTAssertEqual(center.frame.midX, player.bounds.midX)
        XCTAssertEqual(center.frame.midY, player.bounds.midY)
        XCTAssertEqual(center.frame.width, Layout.notePlayButtonSide)
        // Still the preview's own button, with the player's hover ink.
        XCTAssertEqual(center.hoverInset, 4)
        XCTAssertTrue(center.showsHoverShade)
        // The sign sits in the middle of the glass.
        let sign = try XCTUnwrap(center.glyphView())
        XCTAssertEqual(sign.frame.midX, center.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(sign.frame.midY, center.bounds.midY, accuracy: 0.5)
        let controls = buttons(player)
        XCTAssertEqual(controls.count, 4)
        let corners = controls.filter { $0 !== center }
        XCTAssertEqual(corners.count, 3)
        // The speed is a little wider to hold its bold text.
        XCTAssertTrue(corners.allSatisfy {
            $0.frame.width == Layout.notePlayerButtonSide || $0.accessibilityLabel() == "Speed"
        })
        // Every player button has the inspector buttons' hover ink (owner 2026-12-23).
        XCTAssertTrue(controls.allSatisfy { $0.showsHoverShade })
        let slider = try XCTUnwrap(sliders(player).first)
        XCTAssertEqual(slider.trackFillColor, .white)
        XCTAssertTrue(controls.allSatisfy { $0.superview === player })
        // The full-screen Space keeps the mini player's 24 pt buttons over
        // the scrub — sound, speed and full screen together in the middle —
        // play centred on the video, and the centred time-and-track row
        // below (owner 2026-12-21).
        let fullscreen = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Full Screen" })
        try XCTUnwrap(innerButton(fullscreen)).performClick(nil)
        XCTAssertTrue(player.isFullscreen)
        // Hover the player so the controls ride in from the bottom.
        player.mouseEntered(with: NSEvent())
        let scrubCenter = Layout.notePlayerBottomInset + Layout.notePlayerButtonSide / 2
        let deadline = Date().addingTimeInterval(10)
        while player.isFullscreen,
              abs((sliders(player).first?.frame.midY ?? -40) - scrubCenter) > 0.5,
              Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        player.layoutSubtreeIfNeeded()
        let fullControls = buttons(player)
        XCTAssertEqual(fullControls.count, 4)
        // Play stays centred, big enough to find in the full-screen window.
        XCTAssertTrue(fullControls.contains(center))
        XCTAssertEqual(center.frame.midX, player.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(center.frame.midY, player.bounds.midY, accuracy: 0.5)
        XCTAssertEqual(center.frame.width, Layout.notePlayerFullscreenPlaySide)
        let fullSlider = slider
        XCTAssertEqual(fullSlider.controlSize, .regular)
        XCTAssertEqual(fullSlider.frame.midX, player.bounds.midX, accuracy: 0.5)
        XCTAssertLessThanOrEqual(fullSlider.frame.width, Layout.paneContentMaxWidth)
        XCTAssertEqual(fullSlider.frame.width, Layout.paneContentMaxWidth, accuracy: 0.5)
        XCTAssertEqual(
            fullSlider.frame.midY,
            Layout.notePlayerFullscreenBottomInset
                + Layout.notePlayerButtonSide * Layout.notePlayerFullscreenScale / 2,
            accuracy: 0.5
        )
        let stamps = player.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(stamps.count, 2)
        // The stamps flank the scrub by their alignment rects: the label
        // frames carry a two-point inset of their own.
        let sliderRect = fullSlider.alignmentRect(forFrame: fullSlider.frame)
        XCTAssertEqual(
            stamps[0].alignmentRect(forFrame: stamps[0].frame).maxX,
            sliderRect.minX - Layout.notePlayerTrackGap, accuracy: 0.5
        )
        XCTAssertEqual(
            stamps[1].alignmentRect(forFrame: stamps[1].frame).minX,
            sliderRect.maxX + Layout.notePlayerTrackGap, accuracy: 0.5
        )
        // The action buttons: mini player's size, together over the scrub.
        let actions = try XCTUnwrap(fullControls.filter { $0 !== center })
        let ordered = actions.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(ordered.map { $0.accessibilityLabel() }, ["Mute", "Speed", "Full Screen"])
        let fullSide = Layout.notePlayerButtonSide * Layout.notePlayerFullscreenScale
        XCTAssertTrue(actions.allSatisfy {
            $0.frame.width == fullSide || $0.accessibilityLabel() == "Speed"
        })
        let speed = try XCTUnwrap(ordered.first { $0.accessibilityLabel() == "Speed" })
        XCTAssertEqual(speed.frame.midX, player.bounds.midX, accuracy: 0.5)
        for pair in zip(ordered, ordered.dropFirst()) {
            XCTAssertEqual(pair.1.frame.minX - pair.0.frame.maxX, Layout.notePlayerBarGap, accuracy: 0.5)
        }
        for action in actions {
            // Wholely above the scrub, the row's gap over its top edge.
            XCTAssertEqual(action.frame.minY, fullSlider.frame.maxY + Layout.notePlayerBarGap, accuracy: 0.5)
        }
        try XCTUnwrap(innerButton(fullscreen)).performClick(nil)
        XCTAssertFalse(player.isFullscreen)
        // Closing the note closes the player and puts the still back.
        note.closeVideos()
        XCTAssertTrue(note.subviews.compactMap { $0 as? NotePlayer }.isEmpty)
        let again = try XCTUnwrap(buttons(note).first)
        try press(again)
        XCTAssertEqual(note.subviews.compactMap { $0 as? NotePlayer }.map(\.frame), [full])
        // Deleting the block takes the player with it.
        note.setSelectedRange(NSRange(location: (note.string as NSString).length - 2, length: 1))
        note.deleteBackward(nil)
        XCTAssertTrue(note.subviews.compactMap { $0 as? NotePlayer }.isEmpty)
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

    /// A video dragged from the Finder lands in the note at the pointer.
    func test_droppedVideoLandsInTheNote() throws {
        let store = SharedBoardFixture.store
        SharedBoardFixture.clearBoard()
        try store.dispatch([.create(column: .backlog, after: nil, parent: nil, title: "note")])
        let row = store.snapshot(.backlog)[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let note = PageBodyTextView.make(store: store, taskId: row.taskId)
        window.contentView!.addSubview(note)
        note.frame = window.contentView!.bounds
        note.reload()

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

        let pasteboard = NSPasteboard(name: .init("drop-\(UUID().uuidString)"))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL]))
        let drag = FakeFileDrag(pasteboard: pasteboard, location: window.convertPoint(fromScreen: .zero))
        XCTAssertEqual(note.draggingEntered(drag), .copy)
        XCTAssertTrue(note.prepareForDragOperation(drag))
        XCTAssertTrue(note.performDragOperation(drag))
        XCTAssertEqual(store.core.page(id: row.id).map(\.kind), ["video"])
        note.flush()
    }
}

@MainActor
private final class FakeFileDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint

    init(pasteboard: NSPasteboard, location: NSPoint) {
        draggingPasteboard = pasteboard
        draggingLocation = location
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation: NSDraggingFormation { get { .default } set {} }
    var animatesToDestination: Bool { get { false } set {} }
    var numberOfValidItemsForDrop: Int { get { 0 } set {} }
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// A tall image in the pane must scroll, not push the window taller: the
/// pane used to hand its content height to Auto Layout as a requirement.
@MainActor
final class DetailPaneLayoutTests: XCTestCase {
    private static func task(_ title: String, sub: String) throws -> String {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create(title, in: .inProgress)
        let store = SharedBoardFixture.store
        let root = store.snapshot(.inProgress)[0]
        try store.dispatch([.create(column: .inProgress, after: nil, parent: root.id, title: sub)])
        return root.taskId
    }

    /// A note tall enough to put its title under the head.
    private static func tallTask() throws -> String {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("Почитать реддит", in: .inProgress)
        let store = SharedBoardFixture.store
        let root = store.snapshot(.inProgress)[0]
        for index in 1...24 {
            try store.dispatch([.create(
                column: .inProgress, after: nil, parent: root.id, title: "Подзадача \(index)"
            )])
        }
        return root.taskId
    }

    private func notePane() -> (pane: DetailPaneView, window: NSWindow) {
        let pane = DetailPaneView()
        pane.topTrim = 13
        pane.fadeTop = 76
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.contentView = pane
        window.setContentSize(NSSize(width: 440, height: 560))
        return (pane, window)
    }

    private func pinned(in pane: DetailPaneView) throws -> PinnedCheck {
        try XCTUnwrap(pane.subviews.compactMap { $0 as? PinnedCheck }.first)
    }

    private func scroll(_ pane: DetailPaneView, to y: CGFloat) {
        pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        pane.scrollView.reflectScrolledClipView(pane.scrollView.contentView)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: pane.scrollView.contentView)
        pane.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    func test_tall_image_scrolls_and_leaves_the_window_size_alone() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 5000, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tall-\(UUID().uuidString).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let pane = DetailPaneView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.contentView = pane
        let before = window.frame.size

        let id = try Self.task("Task", sub: "sub")
        let store = SharedBoardFixture.store
        let row = store.snapshot(.inProgress)[0].id
        try store.dispatch([.addImage(id: row, path: url.path)])
        try store.dispatch([.addImage(id: row, path: url.path)])
        pane.show(taskId: id, column: .inProgress, store: store)
        pane.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        XCTAssertEqual(window.frame.size, before, "the window must not grow with the content")
        XCTAssertEqual(pane.frame.height, 600, accuracy: 0.5)
        let document = try XCTUnwrap(pane.scrollView.documentView)
        XCTAssertGreaterThan(document.frame.height, 600, "the content is taller than the pane and scrolls")
        XCTAssertLessThan(pane.fittingSize.height, 200, "the pane must not demand its content height")
    }

    /// The page's big checkbox scrolls away; once the title folds under the
    /// head, its small square stays there in the note window (owner 2026-12-21).
    func test_the_checkbox_sticks_in_a_note_window() throws {
        let (pane, window) = notePane()
        let id = try Self.tallTask()
        pane.show(taskId: id, column: .inProgress, store: SharedBoardFixture.store)
        window.orderBack(nil)
        window.layoutIfNeeded()
        pane.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let pinned = try pinned(in: pane)
        XCTAssertTrue(pinned.isHidden, "at rest only the page's own big checkbox is shown")

        scroll(pane, to: 90)
        XCTAssertTrue(pane.titleGone(under: 52))
        XCTAssertFalse(pinned.isHidden)
        let side = Layout.checkboxSize + 2 * PinnedCheck.margin
        XCTAssertEqual(pinned.frame.width, side, accuracy: 0.5)
        XCTAssertEqual(pinned.frame.height, side, accuracy: 0.5)

        scroll(pane, to: -pane.scrollView.contentInsets.top)
        XCTAssertTrue(pinned.isHidden, "back at the top the big checkbox owns the tick again")
    }

    /// The sidebar uses the toolbar's own checkbox rather than a copy inside
    /// the page, but the appearing rule is the same as in the note window.
    func test_the_sidebar_checkbox_appears_only_when_the_title_folds() throws {
        let (pane, window) = notePane()
        var states: [(done: Bool?, title: String?)] = []
        pane.barCheck = { states.append(($0, $1)) }
        let id = try Self.tallTask()
        pane.show(taskId: id, column: .inProgress, store: SharedBoardFixture.store)
        window.orderBack(nil)
        window.layoutIfNeeded()
        pane.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(try XCTUnwrap(states.last).done)

        scroll(pane, to: 90)
        let folded = try XCTUnwrap(states.last)
        XCTAssertEqual(folded.done, false)
        XCTAssertEqual(folded.title, "Почитать реддит")

        scroll(pane, to: -pane.scrollView.contentInsets.top)
        XCTAssertNil(try XCTUnwrap(states.last).done)
    }

    /// Owner 2026-12-21: in a note window the folded title starts right at
    /// the small box's slot; the slot's own 6 pt of air is the visible gap.
    func test_the_note_window_title_stands_beside_the_small_checkbox() throws {
        let id = try Self.tallTask()
        let store = SharedBoardFixture.store
        let notes = NoteWindows(store: store)
        notes.show(id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let window = try XCTUnwrap(NSApp.windows.first {
            $0.contentView is DetailPaneView && $0.title == "Почитать реддит"
        })
        defer { window.close() }
        let pane = try XCTUnwrap(window.contentView as? DetailPaneView)
        // The big checkbox stands under the first light, edge to edge; the small
        // signs middle to middle.
        let editor = try XCTUnwrap(Self.editor(in: pane))
        let red = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertEqual(
            editor.convert(try XCTUnwrap(editor.titleCheckRect()), to: nil).minX,
            red.convert(red.bounds, to: nil).minX, accuracy: 0.25
        )
        XCTAssertEqual(
            editor.convert(editor.textContainerOrigin, to: nil).x + Layout.checkboxSize / 2,
            red.convert(red.bounds, to: nil).midX, accuracy: 0.25
        )
        XCTAssertEqual(
            editor.convert(editor.textContainerOrigin, to: nil).x + Layout.checkboxSize / 2,
            red.convert(red.bounds, to: nil).midX, accuracy: 0.25
        )
        let third = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        // The side pane keeps the same places.
        XCTAssertEqual(editor.textStep, Layout.paneTextStep)
        XCTAssertEqual(editor.titleStep, Layout.paneTitleStep)
        XCTAssertEqual(editor.boxLead, Layout.paneBoxLead)
        // The title starts at the third one's edge, the other words at its edge.
        let middle = try XCTUnwrap(window.standardWindowButton(.miniaturizeButton))
        let style = try XCTUnwrap(editor.textStorage?.attribute(
            .paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(
            editor.convert(editor.textContainerOrigin, to: nil).x + style.headIndent + Layout.letterBearing,
            third.convert(third.bounds, to: nil).minX, accuracy: 0.25
        )
        XCTAssertEqual(
            editor.convert(editor.textContainerOrigin, to: nil).x + editor.textStep + Layout.letterBearing,
            middle.convert(middle.bounds, to: nil).minX, accuracy: 0.25
        )
        scroll(pane, to: 90)

        let pinned = try pinned(in: pane)
        let side = Layout.checkboxSize + 2 * PinnedCheck.margin
        XCTAssertEqual(pinned.frame.width, side, accuracy: 0.5)
        let zoom = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let titlebar = try XCTUnwrap(zoom.superview)
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let found = view as? T { return found }
            for subview in view.subviews {
                if let found = find(type, in: subview) { return found }
            }
            return nil
        }
        titlebar.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(find(FadingLabel.self, in: titlebar))
        XCTAssertEqual(label.stringValue, "Почитать реддит")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(label.superview?.alphaValue ?? 0, 0.9)
        let checkFrame = pinned.convert(pinned.bounds, to: nil)
        let labelFrame = label.convert(label.alignmentRect(forFrame: label.bounds), to: nil)
        XCTAssertEqual(labelFrame.minX, checkFrame.maxX, accuracy: 0.5)
        XCTAssertEqual(labelFrame.midY, checkFrame.midY, accuracy: 1)
    }

    private static func editor(in view: NSView) -> ColumnTextView? {
        (view as? ColumnTextView) ?? view.subviews.lazy.compactMap(editor(in:)).first
    }

    func test_the_empty_pane_says_how_to_open_a_task() throws {
        let pane = DetailPaneView()
        XCTAssertFalse(pane.emptyHint.isHidden)
        let id = try Self.task("Task", sub: "sub")
        pane.show(taskId: id, column: .inProgress, store: SharedBoardFixture.store)
        XCTAssertTrue(pane.emptyHint.isHidden)
        pane.show(taskId: nil, column: .backlog, store: nil)
        XCTAssertFalse(pane.emptyHint.isHidden)
    }

    func test_a_wide_pane_keeps_the_page_narrow_and_centred() throws {
        let pane = DetailPaneView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView = pane
        let id = try Self.task("Task", sub: "sub")
        pane.show(taskId: id, column: .inProgress, store: SharedBoardFixture.store)
        window.layoutIfNeeded()
        let page = try XCTUnwrap(pane.pageEditor?.superview)
        let frame = page.convert(page.bounds, to: pane)
        XCTAssertEqual(window.contentLayoutRect.width, 900, accuracy: 1)
        // The page is 480; the big checkbox hangs out of it, as much on both sides.
        XCTAssertEqual(frame.width - 2 * ColumnTextView.pageEdge, 480, accuracy: 1)
        XCTAssertEqual(frame.midX, pane.bounds.midX, accuracy: 1)
    }

    /// Long text must not stop the pane from being dragged narrower.
    func test_long_text_does_not_set_a_minimum_width() {
        let pane = DetailPaneView()
        let long = String(repeating: "очень длинное название ", count: 20)
        let id = try! Self.task(long, sub: long)
        pane.show(taskId: id, column: .inProgress, store: SharedBoardFixture.store)
        pane.frame = NSRect(x: 0, y: 0, width: 350, height: 600)
        pane.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(pane.fittingSize.width, 350)
    }
}

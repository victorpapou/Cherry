import AppKit
import XCTest
@testable import YattApp

final class CommandPaletteTests: XCTestCase {
    private let items = [
        PaletteItem(kind: .command, title: "Настройки…"),
        PaletteItem(kind: .task, title: "Починить ёлку"),
        PaletteItem(kind: .task, title: "Ёлка: купить"),
        PaletteItem(kind: .note, title: "Дом", body: "в заметке лежит рецепт пирога"),
    ]

    private func titles(_ query: String) -> [String] {
        PaletteSearch.sections(items, query: query).flatMap { $0.items.map(\.title) }
    }

    @MainActor
    func testPaletteStandsOverTheWindowOnAPlate() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        palette.show(items, over: window)
        defer { palette.close() }
        let panel = try XCTUnwrap(palette.field.window)
        XCTAssertGreaterThan(panel.level.rawValue, window.level.rawValue)
        XCTAssertTrue(palette.field.window?.contentView?.subviews.first?.subviews.last is PalettePlate)
    }

    /// ⌘P flashed and shut: `deminiaturize` on an open window made it key late.
    @MainActor
    func testOpenWindowIsNotRestoredFromTheDock() {
        final class Spy: NSWindow {
            var restores = 0
            override func deminiaturize(_ sender: Any?) { restores += 1 }
        }
        let window = Spy(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        palette.show(items, over: window)
        defer { palette.close() }
        XCTAssertEqual(window.restores, 0)
    }

    /// A long list was cut at a line short of the card's edge; only the edge
    /// may cut it, and both ends of the list keep the card's inset.
    @MainActor
    func testLongListRunsToTheCardEdge() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        palette.show((1 ... 30).map { PaletteItem(kind: .command, title: "\($0)") }, over: window)
        defer { palette.close() }
        func find(_ view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(palette.field.window?.contentView.flatMap(find))
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        let inset = CommandPalette.inset - 1
        XCTAssertEqual(scroll.frame.minY, 0)
        XCTAssertEqual(scroll.contentView.bounds.minY, -inset, accuracy: 0.5)
        // The scroller: at the card's right edge, its knob running up to the
        // rule and stopping clear of the round corner at the foot.
        let bar = try XCTUnwrap(scroll.verticalScroller)
        XCTAssertEqual(scroll.convert(bar.frame, to: scroll.superview).maxX, CommandPalette.width, accuracy: 1)
        scroll.tile()
        let slot = bar.convert(bar.rect(for: .knobSlot), to: scroll)
        XCTAssertEqual(slot.minY, CommandPalette.scrollHead, accuracy: 0.5, "\(slot)")
        XCTAssertEqual(scroll.bounds.height - slot.maxY, CommandPalette.scrollStop, accuracy: 0.5, "\(slot)")
        for _ in 1 ..< 30 { palette.step(1) }
        XCTAssertEqual(scroll.contentView.bounds.maxY, table.frame.maxY + inset, accuracy: 0.5)
    }

    func testEmptyQueryShowsCommandsOnly() {
        XCTAssertEqual(titles("  "), ["Настройки…"])
    }

    func testYoIsFoundByYeAndPrefixGoesFirst() {
        XCTAssertEqual(titles("елк"), ["Ёлка: купить", "Починить ёлку"])
    }

    func testEveryWordMustMatch() {
        XCTAssertEqual(titles("купить елка"), ["Ёлка: купить"])
        XCTAssertEqual(titles("купить стол"), [])
    }

    func testNoteIsFoundByItsWordsAndShowsThem() {
        let found = PaletteSearch.sections(items, query: "рецепт")
        XCTAssertEqual(found.map(\.kind), [.note])
        XCTAssertEqual(found.first?.items.first?.detail.contains("рецепт пирога"), true)
    }
}

final class NoteFindTests: XCTestCase {
    func testEveryWordIsFoundOnItsOwn() {
        let hits = NoteFind.hits(in: "Ёлка стоит. Купить шары и елку", query: "елк купить")
        XCTAssertEqual(hits.map(\.location), [0, 12, 26])
    }

    func testOverlappingWordsAreOnePlace() {
        XCTAssertEqual(NoteFind.hits(in: "заметка", query: "замет метка"), [NSRange(location: 0, length: 7)])
    }

    func testNoWordsNoPlaces() {
        XCTAssertEqual(NoteFind.hits(in: "заметка", query: "   "), [])
    }
}

/// ⌘P on a found note: the palette leaves for the capsule and comes back
/// whole; its field was gone after the way back.
@MainActor
final class PaletteCapsuleTests: XCTestCase {
    func testPaletteLeavesForTheCapsuleAndReturnsWhole() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        let items = (1 ... 30).map { PaletteItem(kind: .command, title: "\($0)") }
        palette.show(items, over: window)
        defer { palette.close() }
        /// The field's room from the top of the plate.
        let gap = { (palette.field.superview?.bounds.maxY ?? 0) - palette.field.frame.maxY }
        let field = gap()
        // Left scrolled down, it must come back at the top, the header shown.
        for _ in 1 ..< 30 { palette.step(1) }
        palette.hold()
        palette.leave()
        let end = Date().addingTimeInterval(3)
        while palette.isOpen, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertFalse(palette.isOpen)
        let plate = palette.plateRect(items, query: "", over: window)
        palette.show(items, over: window, query: "")
        XCTAssertEqual(palette.plateRect, plate)
        XCTAssertEqual(palette.field.stringValue, "")
        XCTAssertEqual(gap(), field)
        let root = try XCTUnwrap(palette.field.superview)
        func find(_ view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(find(root))
        XCTAssertEqual(scroll.contentView.bounds.minY, -scroll.contentInsets.top, accuracy: 0.5)
        XCTAssertEqual(root.frame.size, plate.size)
        XCTAssertEqual(palette.field.superview?.subviews.map(\.alphaValue).min(), 1)
    }
}

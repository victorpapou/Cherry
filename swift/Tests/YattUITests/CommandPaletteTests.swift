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
        XCTAssertTrue(palette.field.superview?.subviews.first is PalettePlate)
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

    /// A long list was cut through a row at the foot of the card.
    @MainActor
    func testLongListEndsOnAWholeRow() throws {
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
        scroll.superview?.layoutSubtreeIfNeeded()
        let foot = scroll.contentView.bounds.maxY
        let ends = (0 ..< table.numberOfRows).map { table.rect(ofRow: $0).maxY }
        XCTAssertTrue(ends.contains { abs($0 - foot) <= 1.5 }, "foot \(foot), rows end at \(ends.prefix(12))")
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

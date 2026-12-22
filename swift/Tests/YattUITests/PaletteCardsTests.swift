import AppKit
import XCTest
@testable import YattApp

/// The main actions stand as cards over the list, and leave it while the
/// field is empty (owner 2026-12-22).
@MainActor
final class PaletteCardsTests: XCTestCase {
    private var ran: [String] = []

    private func items() -> [PaletteItem] {
        ["Старт", "Лог", "Настройки"].map { name in
            var item = PaletteItem(kind: .command, title: name, run: { [unowned self] in ran.append(name) })
            if name != "Настройки" { item.card = name }
            return item
        }
    }

    /// The cards stand as far from the field's rule as from the plate's side.
    func testCardsStandEvenlyFromTheTopAndTheSide() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        palette.show(items(), over: window)
        defer { palette.close() }
        let root = try XCTUnwrap(palette.field.superview)
        root.layoutSubtreeIfNeeded()
        func buttons(_ view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        let card = try XCTUnwrap(buttons(root).first)
        card.superview?.layoutSubtreeIfNeeded()
        let box = card.convert(card.bounds, to: root)
        let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertEqual(box.minX, CommandPalette.inset, accuracy: 0.5, "\(box)")
        XCTAssertEqual(scroll.frame.maxY - box.maxY, CommandPalette.inset, accuracy: 0.5, "\(box)")
    }

    func testCardsAreWalkedSidewaysAndRunFromTheKeys() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let palette = CommandPalette()
        func key(_ selector: Selector) -> Bool {
            palette.control(palette.field, textView: NSTextView(), doCommandBy: selector)
        }
        palette.show(items(), over: window)
        XCTAssertTrue(key(#selector(NSResponder.moveRight(_:))))
        palette.runSelected()
        XCTAssertEqual(ran, ["Лог"])

        palette.show(items(), over: window)
        _ = key(#selector(NSResponder.moveDown(_:)))
        // Off the cards the arrows are the field's own.
        XCTAssertFalse(key(#selector(NSResponder.moveLeft(_:))))
        palette.runSelected()
        XCTAssertEqual(ran, ["Лог", "Настройки"])

        // Typed, a card is found as any command.
        palette.show(items(), over: window, query: "стар")
        palette.runSelected()
        XCTAssertEqual(ran, ["Лог", "Настройки", "Старт"])
        palette.close()
    }
}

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

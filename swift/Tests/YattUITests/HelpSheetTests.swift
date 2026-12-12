import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// The help (owner request 2026-12-12): a native «?» button at the main
/// area's bottom-right corner opens a native sheet (`NSWindow.beginSheet`)
/// whose list is a native `NSTableView` — two columns, the system's group
/// rows and alternating stripes. The content comes from the real main menu
/// plus the editor's shortcuts.
@MainActor
final class HelpSheetTests: XCTestCase {
    private func makeScene(collapsed: Bool) -> MainWindowFactory.Scene {
        let scene = MainWindowFactory.make(
            store: SharedBoardFixture.store,
            paneWidth: Layout.paneWidth,
            collapsed: collapsed,
            autosave: false
        )
        scene.window.setContentSize(NSSize(width: 1280, height: 800))
        scene.window.layoutIfNeeded()
        scene.window.layoutIfNeeded()
        return scene
    }

    // MARK: - Entries from the real menu tree

    private func menu(_ items: [NSMenuItem], title: String = "Меню") -> NSMenu {
        let sub = NSMenu(title: title)
        items.forEach(sub.addItem)
        let root = NSMenuItem()
        root.submenu = sub
        let main = NSMenu()
        main.addItem(root)
        return main
    }

    private func item(
        _ title: String, _ key: String, _ mask: NSEvent.ModifierFlags = [.command],
        _ action: Selector = #selector(NSApplication.terminate(_:))
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        return item
    }

    func test_every_special_key_has_its_symbol() {
        let cases: [(String, NSEvent.ModifierFlags, String)] = [
            ("\u{F700}", [], "↑"), ("\u{F701}", [], "↓"), ("\u{F702}", [], "←"), ("\u{F703}", [], "→"),
            ("\r", [], "↩"), ("\u{3}", [], "↩"), ("\t", [], "⇥"), ("\u{19}", [], "⇧⇥"),
            ("\u{8}", [], "⌫"), ("\u{7F}", [], "⌫"), ("\u{F728}", [], "⌦"), ("\u{1b}", [], "⎋"),
            (" ", [], "Пробел"), ("\u{F704}", [], "F1"), ("\u{F70F}", [], "F12"),
            ("f", [.function], "🌐F"), ("Z", [.command], "⇧⌘Z"),
            ("a", [.command, .shift, .option, .control], "⌃⌥⇧⌘A"),
        ]
        for (key, mask, shown) in cases {
            XCTAssertEqual(HelpSheetController.keyCombo(for: item("x", key, mask)), shown)
        }
        XCTAssertEqual(HelpSheetController.plates(of: "⇧⌘F12"), ["⇧", "⌘", "F12"])
        XCTAssertEqual(HelpSheetController.plates(of: "Пробел"), ["Пробел"])
    }

    func test_only_our_visible_items_are_listed() {
        let hidden = item("Скрытый", "h")
        hidden.isHidden = true
        let alternate = item("Другой", "j")
        alternate.isAlternate = true
        let main = menu([
            item("Наш", "a"), hidden, alternate,
            item("Start Dictation", "d", [], Selector(("startDictation:"))),
            item("Emoji & Symbols", " ", [.control, .command], Selector(("orderFrontCharacterPalette:"))),
        ])
        HelpSheetController.markOwn(main)
        // What macOS adds later has no mark.
        main.items[0].submenu!.addItem(item("AutoFill", "k"))
        XCTAssertEqual(
            HelpSheetController.entries(from: main),
            HelpSheetController.editorEntries + [.section("Меню"), .action("Наш", "⌘A")]
        )
    }

    func test_the_list_matches_the_real_main_menu() {
        let main = AppDelegate().makeMainMenu()
        var expected: [String] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if !item.keyEquivalent.isEmpty { expected.append(item.title) }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(main)
        let entries = HelpSheetController.entries(from: main)
        XCTAssertEqual(entries.first, .section("Редактирование"))
        let listed = entries.dropFirst(HelpSheetController.editorEntries.count).compactMap {
            entry -> String? in
            if case .action(let name, _) = entry { return name }
            return nil
        }
        XCTAssertEqual(listed, expected)
        for entry in entries {
            switch entry {
            case .section(let name): print("LIST [\(name)]")
            case .action(let name, let keys): print("LIST \(name) → \(keys)")
            }
        }
    }

    // MARK: - The reuse bug: no plates of other rows accumulate

    func test_the_shortcut_cell_replaces_its_plates_on_reconfigure() {
        let cell = ShortcutCellView()
        cell.configure(shortcuts: "⌘A")
        XCTAssertEqual(cell.shortcutTexts, ["⌘A"])
        // Every key of the combo — its own plate (owner 2026-12-12).
        XCTAssertEqual(cell.keysStack.arrangedSubviews.count, 2)

        // Several combos of one action: key plates through « / ».
        cell.configure(shortcuts: "⌘↓ / ⌘↑")
        XCTAssertEqual(cell.shortcutTexts, ["⌘↓", "⌘↑"])
        XCTAssertEqual(cell.keysStack.arrangedSubviews.count, 5)

        // Reconfigure with fewer combos: nothing of the previous row
        // stays in the reused cell.
        cell.configure(shortcuts: "↩")
        XCTAssertEqual(cell.shortcutTexts, ["↩"])
        XCTAssertEqual(cell.keysStack.arrangedSubviews.count, 1)
    }

    func test_the_scrolled_table_shows_exactly_its_own_combos() throws {
        // A long list (25 rows) scrolled down and up: every visible row
        // carries exactly its own combos — the reused cells are clean.
        let menu = NSMenu(title: "Меню")
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        for key in alphabet {
            let item = NSMenuItem(
                title: "Действие \(key.uppercased())",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: String(key)
            )
            menu.addItem(item)
        }
        let root = NSMenuItem()
        root.submenu = menu
        let main = NSMenu()
        main.addItem(root)
        HelpSheetController.markOwn(main)

        let original = NSApp.mainMenu
        NSApp.mainMenu = main
        defer { NSApp.mainMenu = original }

        let controller = HelpSheetController()
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 620),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        parent.beginSheet(controller.makeSheetWindow()) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let table = try XCTUnwrap(
            controller.view.subviews.compactMap {
                ($0 as? NSScrollView)?.documentView?.subviews.first as? NSTableView
            }.first
        )
        let entries = HelpSheetController.entries(from: main)

        func checkVisible(source: String) throws {
            let range = table.rows(in: table.visibleRect)
            var checked = 0
            for row in range.lowerBound..<range.upperBound {
                guard case .action(_, let combo) = entries[row] else { continue }
                let cell = try XCTUnwrap(
                    table.view(atColumn: 1, row: row, makeIfNecessary: false)
                        as? ShortcutCellView, source
                )
                XCTAssertEqual(
                    cell.shortcutTexts,
                    combo.components(separatedBy: " / "),
                    "\(source): row \(row)"
                )
                checked += 1
            }
            XCTAssertGreaterThan(checked, 0, source)
        }

        table.scrollRowToVisible(entries.count - 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try checkVisible(source: "scrolled to the bottom")

        table.scrollRowToVisible(1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try checkVisible(source: "scrolled back to the top")
    }

    // MARK: - The button and the sheet

    func test_the_board_hosts_the_native_help_button() throws {
        let scene = makeScene(collapsed: false)
        let board = scene.board
        let button = try XCTUnwrap(
            board.subviews.compactMap { $0 as? NSButton }
                .first { $0.accessibilityLabel() == "Справка" }
        )
        // An ordinary large button with the plain «?».
        XCTAssertEqual(button.bezelStyle, .helpButton)
        XCTAssertEqual(button.controlSize, .large)
        XCTAssertTrue(button.isBordered)
        let inBoard = button.convert(button.bounds, to: board)
        // Pinned to the main area's corner: the safe area respects the
        // open pane (window width − pane − inset).
        XCTAssertEqual(
            inBoard.maxX,
            board.bounds.width - board.safeAreaInsets.right - Layout.helpButtonInset,
            accuracy: 4
        )
        XCTAssertEqual(
            inBoard.maxY,
            board.bounds.height - Layout.helpButtonInset,
            accuracy: 4
        )
        // The factory wires the button to the sheet.
        XCTAssertNotNil(board.onHelp)
    }

    func test_the_sheet_presents_over_a_window_and_ends() throws {
        // A plain parent window: the sheet session must not touch the
        // scene's toolbar machinery (a bar assembles its items
        // asynchronously, and a sheet's key-window passes interfere with
        // that in a test process with several windows). The scene's wiring
        // («?» → `showHelp` → one sheet at a time) is checked by reading
        // and by the button test above.
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        parent.setIsVisible(false)

        let controller = HelpSheetController()
        parent.beginSheet(controller.makeSheetWindow()) { _ in }
        XCTAssertEqual(parent.sheets.count, 1)

        let sheet = try XCTUnwrap(parent.sheets.first)
        // The native list: two columns, as many rows as the real menus
        // (tests run without an installed menu: the editor's entries).
        let table = try XCTUnwrap(
            controller.view.subviews.compactMap {
                ($0 as? NSScrollView)?.documentView?.subviews.first as? NSTableView
            }.first
        )
        XCTAssertEqual(table.numberOfColumns, 2)
        XCTAssertTrue(table.usesAlternatingRowBackgroundColors)
        XCTAssertEqual(
            table.numberOfRows,
            HelpSheetController.entries(from: NSApp.mainMenu ?? NSMenu()).count
        )
        // Group rows for the sections.
        let entries = HelpSheetController.entries(from: NSApp.mainMenu ?? NSMenu())
        let sectionIndex = try XCTUnwrap(
            entries.firstIndex { if case .section = $0 { return true } else { return false } }
        )
        XCTAssertTrue(table.delegate!.tableView!(table, isGroupRow: sectionIndex))

        // «Понятно» (the default button) ends the sheet: the system manages
        // Return for it — `beginSheet` clears the button's keyEquivalent
        // once the sheet is key and routes Return to the default cell.
        let done = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? NSButton }
                .first { $0.title == "Понятно" }
        )
        XCTAssertEqual(done.controlSize, .large)
        XCTAssertEqual(sheet.defaultButtonCell?.title, "Понятно")
        done.performClick(nil)
        // The dismissal's completion runs on the loop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(parent.sheets.isEmpty)
    }
}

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

    func test_entries_come_from_a_real_menu_tree() {
        let editMenu = NSMenu(title: "Правка")
        let undo = NSMenuItem(
            title: "Отменить",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "z"
        )
        editMenu.addItem(undo)
        let redo = NSMenuItem(
            title: "Повторить",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "\t"
        )
        redo.keyEquivalentModifierMask = [.shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        // A keyed item without an action is not a shortcut.
        editMenu.addItem(NSMenuItem(title: "Мёртвый", action: nil, keyEquivalent: "x"))

        let appMenu = NSMenu(title: "")
        appMenu.addItem(NSMenuItem(title: "Пустой", action: nil, keyEquivalent: ""))

        let main = NSMenu()
        for submenu in [appMenu, editMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }

        // The untitled menu becomes «Приложение» (its items carry no keys —
        // no section); «Правка» lists only its live keyed items; the
        // editor's section closes the list.
        let entries = HelpSheetController.entries(from: main)
        XCTAssertEqual(
            entries,
            [.section("Правка"),
             .action("Отменить", "⌘Z"),
             .action("Повторить", "⇧⇥")] + HelpSheetController.editorEntries
        )
    }

    func test_editor_entries_list_the_shortcuts_outside_the_menus() {
        // The editor's shortcuts the menus do not carry (owner request:
        // from one place in the code); the clean notation: one combo per
        // plate, several combos of an action through « / ».
        XCTAssertEqual(
            HelpSheetController.editorEntries,
            [.section("Редактирование"),
             .action("Новая задача", "↩"),
             .action("Удалить пустую задачу", "⌫"),
             .action("Отметить выполненной", "⌘↩"),
             .action("Выше / ниже в колонке", "⌘↓ / ⌘↑")]
        )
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
                ($0 as? NSScrollView)?.documentView as? NSTableView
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
        // A small glass («LG») button with the plain «?».
        XCTAssertEqual(button.bezelStyle, .glass)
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
                ($0 as? NSScrollView)?.documentView as? NSTableView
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

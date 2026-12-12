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
        // from one place in the code).
        XCTAssertEqual(
            HelpSheetController.editorEntries,
            [.section("Редактирование"),
             .action("Новая задача", "⏎"),
             .action("Удалить пустую задачу", "⌫"),
             .action("Отметить выполненной", "⌘⏎"),
             .action("Выше / ниже в колонке", "⌘↑ ⌘↓")]
        )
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

    func test_kbd_keys_view_splits_combos_into_plates() {
        // «⌘↑ ⌘↓» — two groups of two plates; a single key — one plate.
        let combo = KbdKeysView(keys: "⌘↑ ⌘↓")
        XCTAssertEqual(combo.plateCount, 4)
        XCTAssertEqual(combo.groupCount, 2)

        let single = KbdKeysView(keys: "⏎")
        XCTAssertEqual(single.plateCount, 1)
        XCTAssertEqual(single.groupCount, 1)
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

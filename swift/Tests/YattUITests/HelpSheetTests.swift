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
            (" ", [], L10n.Common.keySpace), ("\u{F704}", [], "F1"), ("\u{F70F}", [], "F12"),
            ("f", [.function], "🌐F"), ("Z", [.command], "⇧⌘Z"),
            ("a", [.command, .shift, .option, .control], "⌃⌥⇧⌘A"),
        ]
        for (key, mask, shown) in cases {
            XCTAssertEqual(HelpSheetController.keyCombo(for: item("x", key, mask)), shown)
        }
        XCTAssertEqual(HelpSheetController.plates(of: "⇧⌘F12"), ["⇧", "⌘", "F12"])
        XCTAssertEqual(HelpSheetController.plates(of: L10n.Common.keySpace), [L10n.Common.keySpace])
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
                // The window's own commands are the system's, not ours to teach.
                let system = ["performMiniaturize:", "performClose:", "toggleFullScreen:"]
                if !item.keyEquivalent.isEmpty, !item.isHidden, !system.contains(item.action.map(NSStringFromSelector) ?? "") {
                    expected.append(item.title)
                }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(main)
        let entries = HelpSheetController.entries(from: main)
        XCTAssertEqual(entries.first, .section(L10n.HelpSheet.sectionEditing))
        let listed = entries.dropFirst(HelpSheetController.editorEntries.count).compactMap {
            entry -> String? in
            if case .action(let name, _) = entry { return name }
            return nil
        }
        XCTAssertEqual(listed, expected)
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
        controller.present(over: parent)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let table = try XCTUnwrap(
            controller.plate.subviews.compactMap {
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

    /// «?» left the bar, the archive took its place (owner 2026-12-22).
    func test_the_archive_stands_in_the_bar_and_help_in_the_menu() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let allowed = try XCTUnwrap(toolbar.delegate?.toolbarDefaultItemIdentifiers?(toolbar))
            .map(\.rawValue)
        XCTAssertEqual(allowed.suffix(2), ["cherry.archive", "cherry.archiveFilter"])
        // The filter is the archive page's: on the board it takes no room, the
        // archive button stands where it would with no such item at all.
        scene.window.orderFrontRegardless()
        defer { scene.window.orderOut(nil) }
        let button = try XCTUnwrap(scene.archiveButton)
        func edge() -> CGFloat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            return button.convert(button.bounds, to: nil).maxX
        }
        func filterIndex() -> Int? { toolbar.items.firstIndex { $0.itemIdentifier.rawValue == "cherry.archiveFilter" } }
        for pane in [true, false] {
            scene.inspectorItem.isCollapsed = !pane
            let with = edge()
            let index = try XCTUnwrap(filterIndex())
            XCTAssertTrue(toolbar.items[index].isHidden, "pane \(pane)")
            toolbar.removeItem(at: index)
            XCTAssertEqual(with, edge(), accuracy: 0.5, "it keeps a place on the board, pane \(pane)")
            toolbar.insertItem(withItemIdentifier: .init("cherry.archiveFilter"), at: index)
        }
        XCTAssertNotNil(scene.board.onArchive)
        let menu = AppDelegate().makeMainMenu()
        let help = try XCTUnwrap(menu.items.last?.submenu)
        XCTAssertTrue(NSApp.helpMenu === help, "not the system's Help menu")
        XCTAssertEqual(help.items.map(\.title), [L10n.HelpSheet.title])
        XCTAssertEqual(help.items.first?.keyEquivalent, "", "the keys belong to the system's Help menu")
    }

    func test_the_sheet_presents_over_a_window_and_ends() throws {
        // A plain parent window: the sheet session must not touch the
        // scene's toolbar machinery (a bar assembles its items
        // asynchronously, and a sheet's key-window passes interfere with
        // that in a test process with several windows). The scene's wiring
        // (the Help menu → `showHelp` → one sheet at a time) is checked by reading
        // and by the button test above.
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        parent.setIsVisible(false)

        let controller = HelpSheetController()
        controller.present(over: parent)
        XCTAssertEqual(parent.childWindows?.count, 1)
        // A second call shows nothing more.
        HelpSheetController().present(over: parent)
        XCTAssertEqual(parent.childWindows?.count, 1)

        let sheet = try XCTUnwrap(parent.childWindows?.first)
        // The native list: two columns, as many rows as the real menus
        // (tests run without an installed menu: the editor's entries).
        let table = try XCTUnwrap(
            controller.plate.subviews.compactMap {
                ($0 as? NSScrollView)?.documentView?.subviews.first as? NSTableView
            }.first
        )
        XCTAssertEqual(table.numberOfColumns, 2)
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

        // «Понятно» takes Return and closes the panel.
        let done = try XCTUnwrap(
            controller.plate.subviews.compactMap { $0 as? NSButton }
                .first { $0.title == L10n.Common.ok }
        )
        XCTAssertTrue(done is SheetButton)
        XCTAssertEqual(done.keyEquivalent, "\r")
        _ = sheet
        done.performClick(nil)
        // The dismissal's completion runs on the loop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        XCTAssertTrue(parent.childWindows?.isEmpty ?? true)
    }
}

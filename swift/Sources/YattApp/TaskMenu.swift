import AppKit
import YattFFIBindings
import YattUI

/// Phase 3b: the items of the native «Задача» menu, shared by the main menu
/// and the editor context menu (owner 2026-12-12: the same items in both).
/// Task actions are delivered to the focused column editor: with `nil` target
/// through the responder chain, in the context menu bound to the clicked
/// editor. The texts are verbatim from the task description.
@MainActor
enum TaskMenu {
    /// The one non-task item: the `auto_move_done` checkbox. Its target is
    /// the app delegate (always enabled, no editor needed).
    static var settingsTitle: String { L10n.TaskMenu.autoMove }

    private static let leftArrow = String(
        UnicodeScalar(NSLeftArrowFunctionKey)!
    )
    private static let rightArrow = String(
        UnicodeScalar(NSRightArrowFunctionKey)!
    )

    /// The task items in the task's own order, ending with the separator
    /// before the settings checkbox.
    static func makeTaskItems(target: AnyObject?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        items.append(
            item(
                L10n.TaskMenu.markDone,
                action: #selector(ColumnTextView.menuToggleDone(_:)),
                key: "",
                mask: [],
                target: target
            )
        )
        items.append(
            item(
                L10n.TaskMenu.indent,
                action: #selector(ColumnTextView.menuIndentRight(_:)),
                key: "\t",
                mask: [],
                target: target
            )
        )
        items.append(
            item(
                L10n.TaskMenu.outdent,
                action: #selector(ColumnTextView.menuIndentLeft(_:)),
                key: "\t",
                mask: [.shift],
                target: target
            )
        )

        let moveTo = NSMenuItem(title: L10n.TaskMenu.moveTo, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: L10n.TaskMenu.moveTo)
        for column in ColumnId.all {
            let entry = NSMenuItem(
                title: column.presentation.title,
                action: #selector(ColumnTextView.menuMoveTo(_:)),
                keyEquivalent: ""
            )
            entry.representedObject = column
            entry.target = target
            submenu.addItem(entry)
        }
        moveTo.submenu = submenu
        items.append(moveTo)

        // «Переместить в соседнюю колонку»: two items, ⌘⌥← previous column,
        // ⌘⌥→ next; the tags pick the direction. Disabled at the board edges
        // by `validateMenuItem`.
        items.append(
            item(
                L10n.TaskMenu.movePrev,
                action: #selector(ColumnTextView.menuMoveToNeighbor(_:)),
                key: leftArrow,
                mask: [.command, .option],
                target: target,
                tag: 0
            )
        )
        items.append(
            item(
                L10n.TaskMenu.moveNext,
                action: #selector(ColumnTextView.menuMoveToNeighbor(_:)),
                key: rightArrow,
                mask: [.command, .option],
                target: target,
                tag: 1
            )
        )

        items.append(
            item(
                L10n.TaskMenu.addPicture,
                action: #selector(ColumnTextView.menuAddImage(_:)),
                key: "",
                mask: [],
                target: target
            )
        )
        items.append(
            item(
                L10n.TaskMenu.delete,
                action: #selector(ColumnTextView.menuDelete(_:)),
                key: "\u{8}",
                mask: [.command],
                target: target
            )
        )
        return items
    }

    /// «Переместить в спейс»: each other space, at its column of the same
    /// name, else its first. Only in the context menu, built anew every time.
    static func makeSpaceItem(store: BoardStore, from column: ColumnId, target: AnyObject?) -> NSMenuItem? {
        let others = store.spaces.filter { $0.id != store.currentSpace }
        guard !others.isEmpty else { return nil }
        let submenu = NSMenu()
        for space in others {
            let entry = NSMenuItem(
                title: space.name, action: #selector(ColumnTextView.menuMoveTo(_:)), keyEquivalent: ""
            )
            entry.representedObject = store.destination(in: space.id, from: column)
            entry.target = target
            submenu.addItem(entry)
        }
        let item = NSMenuItem(title: L10n.TaskMenu.moveToSpace, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    /// «Отправить в Notion»: the picked tasks, to the end of the open page.
    static func makeNotionItem(target: AnyObject?) -> NSMenuItem {
        item(L10n.Notion.send, action: #selector(ColumnTextView.menuSendToNotion(_:)), key: "", mask: [], target: target)
    }

    /// The settings checkbox for the target that owns `toggleAutoMoveDone`
    /// (the app delegate in the main menu, the same delegate from the context
    /// menu). Validation keeps the checkmark in sync with the setting.
    static func makeSettingsItem(target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(
            title: settingsTitle,
            action: #selector(AppDelegate.toggleAutoMoveDone(_:)),
            keyEquivalent: ""
        )
        item.target = target
        return item
    }

    private static func item(
        _ title: String,
        action: Selector,
        key: String,
        mask: NSEvent.ModifierFlags,
        target: AnyObject?,
        tag: Int = 0
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        item.target = target
        item.tag = tag
        return item
    }
}

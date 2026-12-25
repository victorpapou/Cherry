import AppKit
import YattFFIBindings
import CherryUI

/// What ⌘P offers: the app's commands, every task of every space, and the
/// tasks' notes.
extension AppDelegate {
    @objc func showPalette(_ sender: Any?) {
        guard let scene, store != nil else { return }
        if palette.isOpen { return palette.close() }
        noteWindows?.flush()
        scene.closeArchivePopup()
        scene.board.flushPendingEdits()
        showMainWindow()
        palette.show(paletteCommands() + paletteTasks(), over: scene.window)
    }

    /// Opens a note found by its words and turns the palette into the capsule
    /// at the foot of the window.
    func paletteFind(_ query: String, taskId: String, space: String, column: ColumnId) {
        guard let scene else { return }
        palette.hold()
        let plate = palette.plateRect
        paletteOpen(taskId, space: space, column: column)
        let pane = FocusMode.isOn ? noteWindows?.pane(of: taskId) : scene.pane.detail
        guard let pane, let window = pane.window, let find = pane.startFind(query, from: plate)
        else { return palette.close() }
        find.onClose = { [weak self, weak pane, weak find] query in
            if let pane, let find { self?.paletteReturn(query, from: find, of: pane) }
        }
        palette.leave()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(find.field)
        // The caret after the words, not all of them taken.
        find.field.currentEditor()?.selectedRange = NSRange(location: find.field.stringValue.utf16.count, length: 0)
        DispatchQueue.main.async { [weak find] in find?.reveal() }
    }

    /// Esc or the cross on the capsule: it grows back into the palette, the
    /// words still in its field.
    private func paletteReturn(_ query: String, from find: NoteFind, of pane: DetailPaneView) {
        guard let window = find.window else { return pane.endFind() }
        noteWindows?.flush()
        pane.bodyEditor?.flush()
        let items = paletteCommands() + paletteTasks()
        let plate = palette.plateRect(items, query: query, over: window)
        find.leave(to: plate) { [weak self, weak pane, weak window] in
            guard let self, let window else { return }
            pane?.endFind()
            palette.show(items, over: window, query: query)
        }
    }

    func paletteCommands() -> [PaletteItem] {
        guard let store, let scene else { return [] }
        func command(_ key: String, _ symbol: String, _ keys: String = "", _ run: @escaping () -> Void) -> PaletteItem {
            PaletteItem(kind: .command, title: L10n.text(key), detail: keys, symbol: symbol, run: run)
        }
        func stays(_ item: PaletteItem) -> PaletteItem {
            var item = item
            item.stays = true
            return item
        }
        func card(_ name: String, _ key: String, _ symbol: String, _ keys: String = "", _ run: @escaping () -> Void) -> PaletteItem {
            var item = command(key, symbol, keys, run)
            item.card = L10n.text(name)
            return item
        }
        var items = [
            command("palette-new-task", "plus") { [weak self] in self?.paletteNewTask() },
            // The cards: the timer, its log and the archive, four at most (owner 2026-12-22).
            card("palette-card-stopwatch", "palette-stopwatch", "stopwatch") { [weak scene] in scene?.board.onPlay?() },
            card("palette-card-pomodoro", "palette-pomodoro", "timer") { [weak scene] in scene?.board.onPomodoro?() },
            // The archive takes the commands' place; the plate stays up.
            stays(card("palette-card-archive", "sidebar-archive", "archivebox", "⇧⌘A") { [weak self, weak scene] in
                guard !FocusMode.isOn else { return NSSound.beep() }
                // Already on the archive's page: nothing to open over it.
                if scene?.board.library != nil { self?.palette.close(); return }
                scene?.showArchiveWindow()
            }),
            card("palette-card-log", "menu-time-log", "clock", "⌘L") { [weak self] in self?.showTimeLog(nil) },
            command("palette-stop-timer", "stop") { [weak scene] in scene?.board.onStop?() },
            command("menu-task-panel", "sidebar.right", "⌥⌘I") { [weak scene] in scene?.toggleInspector() },
            command("palette-new-space", "square.stack") { [weak scene] in scene?.board.spaceTabs.onAdd?() },
            command("menu-fullscreen", "arrow.up.left.and.arrow.down.right", "⌃⌘F") { [weak scene] in
                scene?.window.toggleFullScreen(nil)
            },
            command("menu-settings", "gearshape", "⌘,") { [weak self] in self?.showSettingsAction(nil) },
            command("help-sheet-title", "keyboard") { [weak scene] in scene?.showHelp() },
            command("help-check-updates", "arrow.down.circle") { [weak self] in
                self?.checkForUpdatesAction(nil)
            },
        ]
        for (index, space) in store.spaces.enumerated() where space.id != store.currentSpace {
            items.append(PaletteItem(
                kind: .command, title: L10n.text("palette-go-space", ["name": space.name]),
                detail: index < 9 ? "⌘\(index + 1)" : "", symbol: "square.on.square",
                run: { [weak scene] in
                    scene?.closeArchive()
                    scene?.board.selectSpace(space.id)
                }
            ))
        }
        return items
    }

    func paletteTasks() -> [PaletteItem] {
        guard let store else { return [] }
        var tasks: [PaletteItem] = []
        var notes: [PaletteItem] = []
        for space in store.spaces {
            for column in space.columns {
                for row in store.core.snapshot(column: column.id) where !row.title.isEmpty || row.hasNote {
                    let title = row.title.isEmpty ? L10n.text("palette-untitled") : row.title
                    let place = "\(space.name) · \(column.name)"
                    let open = { [weak self] in _ = self?.paletteOpen(row.taskId, space: space.id, column: column.id) }
                    tasks.append(PaletteItem(
                        kind: .task, title: title, detail: place,
                        symbol: row.done ? "checkmark.square" : "square", run: open
                    ))
                    guard row.hasNote else { continue }
                    let body = store.core.page(id: row.taskId)
                        .filter { $0.kind != "image" }.map(\.text).joined(separator: "\n")
                    var note = PaletteItem(
                        kind: .note, title: title, detail: place, body: body, symbol: "note.text", run: open
                    )
                    note.found = { [weak self] query in
                        self?.paletteFind(query, taskId: row.taskId, space: space.id, column: column.id)
                    }
                    notes.append(note)
                }
            }
        }
        return tasks + notes
    }
}

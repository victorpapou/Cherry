import AppKit
import YattFFIBindings
import YattUI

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
    /// at the foot of its page.
    func paletteFind(_ query: String, taskId: String, space: String, column: ColumnId) {
        guard let scene else { return }
        palette.hold()
        // A shut panel slides in first: the capsule needs its final place.
        let slides = !FocusMode.isOn && !scene.isInspectorShown
        paletteOpen(taskId, space: space, column: column)
        DispatchQueue.main.asyncAfter(deadline: .now() + (slides ? 0.35 : 0.02)) { [weak self] in
            guard let self, let scene = self.scene else { return }
            let pane = FocusMode.isOn ? noteWindows?.pane(of: taskId) : scene.pane.detail
            guard let pane, let window = pane.window else { return palette.close() }
            window.layoutIfNeeded()
            let target = window.convertToScreen(pane.convert(pane.findFrame, to: nil))
            palette.morph(to: target) { [weak pane, weak window] in
                guard let pane, let window, let find = pane.startFind(query) else { return }
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(find.field)
                // The caret after the words, not all of them taken.
                find.field.currentEditor()?.selectedRange = NSRange(location: find.field.stringValue.utf16.count, length: 0)
                find.reveal()
            }
        }
    }

    private func paletteCommands() -> [PaletteItem] {
        guard let store, let scene else { return [] }
        func command(_ key: String, _ symbol: String, _ keys: String = "", _ run: @escaping () -> Void) -> PaletteItem {
            PaletteItem(kind: .command, title: L10n.text(key), detail: keys, symbol: symbol, run: run)
        }
        var items = [
            command("palette-new-task", "plus") { [weak self] in self?.paletteNewTask() },
            command("menu-task-panel", "sidebar.right", "⌥⌘I") { [weak scene] in scene?.toggleInspector() },
            command("palette-stopwatch", "stopwatch") { [weak scene] in scene?.board.onPlay?() },
            command("palette-pomodoro", "timer") { [weak scene] in scene?.board.onPomodoro?() },
            command("palette-stop-timer", "stop") { [weak scene] in scene?.board.onStop?() },
            command("menu-time-log", "clock", "⌘L") { [weak self] in self?.showTimeLog(nil) },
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

    private func paletteTasks() -> [PaletteItem] {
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
                    let body = store.core.page(id: row.id)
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

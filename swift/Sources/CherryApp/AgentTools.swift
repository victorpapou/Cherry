import AppKit
import YattFFIBindings
import CherryUI

/// What the agent's tools do, through the same store as the hand: the board
/// redraws at once and each change is one step of undo.
@MainActor
struct AgentTools {
    let store: BoardStore
    /// Text still in the editors is saved before the agent reads or writes.
    var flush: () -> Void = {}

    /// The tab of the space being worked in shows it; a failed call wiggles.
    private func touched(_ name: String, _ arguments: [String: Any], failed: Bool) {
        guard name != "list_spaces" else { return }
        let task = arguments["id"] as? String ?? arguments["parent"] as? String
        let column = arguments["column"] as? String
        let space = task.flatMap { id in rows().first { $0.row.taskId == id }?.space.id }
            ?? arguments["space"] as? String
            ?? column.flatMap { id in store.spaces.first { $0.columns.contains { $0.id.value == id } }?.id }
            ?? store.currentSpace
        NotificationCenter.default.post(name: SpaceTabs.agentAt, object: space)
        if failed { NotificationCenter.default.post(name: SpaceTabs.agentFailedAt, object: space) }
    }

    private struct Found {
        let space: SpaceInfo
        let column: ColumnInfo
        let row: TaskRow
    }

    func call(_ name: String, _ arguments: [String: Any]) throws -> String {
        flush()
        var failed = false
        defer { touched(name, arguments, failed: failed) }
        Telemetry.byAgent = true
        defer { Telemetry.byAgent = false }
        Telemetry.send("Agent.toolCalled", ["tool": name])
        do {
        func text(_ key: String) throws -> String {
            guard let value = arguments[key] as? String,
                  !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AgentProtocol.Failure(L10n.Agent.needArg(key))
            }
            return value
        }
        switch name {
        case "list_spaces":
            return json(store.spaces.map { space in
                [
                    "id": space.id, "name": space.name,
                    "columns": space.columns.map {
                        ["id": $0.id.value, "name": $0.name, "done_column": $0.done] as [String: Any]
                    },
                ] as [String: Any]
            })
        case "list_tasks":
            let all = arguments["include_done"] as? Bool ?? false
            let inSpace = arguments["space"] as? String, inColumn = arguments["column"] as? String
            return json(rows().filter {
                (all || !$0.row.done) && (inSpace == nil || $0.space.id == inSpace)
                    && (inColumn == nil || $0.column.id.value == inColumn)
            }.map(line))
        case "search":
            let needle = try text("query")
            return json(rows().filter { found in
                found.row.title.localizedCaseInsensitiveContains(needle)
                    || found.row.hasNote && store.core.page(id: found.row.id).contains {
                        $0.text.localizedCaseInsensitiveContains(needle)
                    }
            }.map(line))
        case "get_task":
            let found = try task(try text("id"))
            guard let markdown = store.core.taskMarkdown(id: found.row.id, withIds: false) else {
                throw AgentProtocol.Failure(L10n.Agent.noTask)
            }
            return markdown
        case "add_task":
            let title = try text("title")
            let parent = try (arguments["parent"] as? String).map(task)
            let column = try parent?.column ?? self.column(try text("column"))
            let before = Set(store.core.snapshot(column: column.id).map(\.taskId))
            try store.dispatch([.create(column: column.id, after: nil, parent: parent?.row.id, title: title)])
            let made = store.core.snapshot(column: column.id).first { !before.contains($0.taskId) }
            made.map { AgentPresence.touch($0.taskId) }
            return json(["id": made?.taskId ?? ""])
        case "set_done":
            let found = try task(try text("id"))
            try store.dispatch([.setDone(id: found.row.id, done: arguments["done"] as? Bool ?? true)])
            return "ok"
        case "rename_task":
            let found = try task(try text("id"))
            try store.dispatch([.rename(id: found.row.id, title: try text("title"))])
            return "ok"
        case "move_task":
            let found = try task(try text("id"))
            let to = try column(try text("column"))
            try store.dispatch([.move(ids: [found.row.id], to: to.id, after: nil)])
            return "ok"
        case "delete_task":
            // Exactly one task a call (owner 2026-12-17); the subtasks move
            // up a level, as they do for a hand deletion. One dispatch = one
            // undo step, ⌘Z brings the task back with its TaskId.
            let found = try task(try text("id"))
            try store.dispatch([.delete(ids: [found.row.id])])
            return "ok"
        case "append_note":
            let found = try task(try text("id"))
            try append(try text("markdown"), to: found.row.id)
            return "ok"
        case "edit_note":
            let found = try task(try text("id"))
            try edit(try text("old_text"), into: arguments["new_text"] as? String ?? "", of: found.row.id)
            return "ok"
        case "add_column":
            let space = try text("space")
            guard store.spaces.contains(where: { $0.id == space }) else {
                throw AgentProtocol.Failure(L10n.Agent.noSpace)
            }
            let icon = arguments["icon"] as? String ?? "tray"
            let known = NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil
            let id = try store.addColumn(name: try text("name"), icon: known ? icon : "tray", space: space)
            return json(["id": id.value])
        default:
            throw AgentProtocol.Failure(L10n.Agent.noTool(name))
        }
        } catch {
            failed = true
            throw error
        }
    }

    /// Replaces the one place the note says `old`, as `get_task` shows it: a
    /// stretch of text, or a picture's or video's whole `![…](…)` line, which
    /// goes. One undo step.
    private func edit(_ old: String, into new: String, of id: String) throws {
        let blocks = store.core.page(id: id).filter { ["paragraph", "image", "video", "table"].contains($0.kind) }
        var found = 0
        let items: [PageItem] = blocks.compactMap { block in
            if block.kind != "paragraph" {
                let line = "![\(block.name)](../attachments/\((block.path as NSString).lastPathComponent))"
                guard line == old.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    return PageItem(block: block.id, text: "")
                }
                found += 1
                return nil
            }
            let times = block.text.components(separatedBy: old).count - 1
            guard times > 0 else { return PageItem(block: "", text: block.text) }
            found += times
            let text = block.text.replacingOccurrences(of: old, with: new)
                .trimmingCharacters(in: .newlines)
            return text.isEmpty ? nil : PageItem(block: "", text: text)
        }
        // A media line swapped for words is two calls: remove, then append.
        guard !old.isEmpty, found == 1 else {
            throw AgentProtocol.Failure("old_text must be in the note exactly once, found \(found)")
        }
        try store.dispatch([.setPageContent(id: id, items: items)])
    }

    /// Markdown to the end of the note, one undo step. A picture's link may
    /// be a path, a `file://` or a web address: the core takes paths, so a
    /// web picture is brought to a temporary file first.
    private func append(_ markdown: String, to id: String) throws {
        var text = markdown
        var temporary: [URL] = []
        defer { temporary.forEach { try? FileManager.default.removeItem(at: $0) } }
        let link = /!\[[^\]\n]*\]\(<?([^)\n>]+)>?\)/
        for match in markdown.matches(of: link).reversed() {
            let target = String(match.output.1)
            let path: String
            if target.hasPrefix("http://") || target.hasPrefix("https://") {
                let file = try download(target)
                temporary.append(file)
                path = file.path
            } else if let url = URL(string: target), url.isFileURL {
                path = url.path
            } else {
                path = (target as NSString).expandingTildeInPath
            }
            guard path.hasPrefix("/") else { continue }
            text.replaceSubrange(match.range, with: "![](\(path))")
        }
        try store.dispatch([.appendNote(id: id, markdown: text)])
    }

    /// Waits on the main thread: the call is one answer, and ten seconds at
    /// the most.
    private func download(_ address: String) throws -> URL {
        guard let url = URL(string: address) else { throw AgentProtocol.Failure(L10n.Agent.needArg("url")) }
        final class Box: @unchecked Sendable { var data: Data? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { box.data = data }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 10) == .timedOut { task.cancel() }
        guard let data = box.data, data.count < 20_000_000, NSImage(data: data) != nil else {
            throw AgentProtocol.Failure("No picture at \(address)")
        }
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try data.write(to: file)
        return file
    }

    private func rows() -> [Found] {
        store.spaces.flatMap { space in
            space.columns.flatMap { column in
                store.core.snapshot(column: column.id).map { Found(space: space, column: column, row: $0) }
            }
        }
    }

    /// A task by the id that stays with it from column to column.
    private func task(_ id: String) throws -> Found {
        let found = try find(id)
        AgentPresence.touch(found.row.taskId)
        return found
    }

    private func find(_ id: String) throws -> Found {
        guard let found = rows().first(where: { $0.row.taskId == id }) else {
            throw AgentProtocol.Failure(L10n.Agent.noTaskId(id))
        }
        return found
    }

    private func column(_ id: String) throws -> ColumnInfo {
        guard let column = store.spaces.flatMap(\.columns).first(where: { $0.id.value == id }) else {
            throw AgentProtocol.Failure(L10n.Agent.noColumnId(id))
        }
        return column
    }

    private func line(_ found: Found) -> [String: Any] {
        var line: [String: Any] = [
            "id": found.row.taskId, "title": found.row.title, "done": found.row.done,
            "space": found.space.name, "column": found.column.name,
        ]
        if found.row.depth > 0 { line["depth"] = found.row.depth }
        if found.row.hasNote { line["has_note"] = true }
        return line
    }

    private func json(_ object: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

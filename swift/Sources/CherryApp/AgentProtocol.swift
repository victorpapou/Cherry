import Foundation
import CherryUI

/// The MCP the agent speaks: JSON-RPC, one message a line. The same in the
/// bridge (`Cherry --mcp`, which the agent starts) and in the app.
enum AgentProtocol {
    struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    typealias Call = (_ name: String, _ arguments: [String: Any]) throws -> String

    static var closed: String { L10n.Agent.closed }

    /// The answer to one message; nil for a notification.
    static func reply(to line: Data, call: Call) -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
        }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        var answer: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch message["method"] as? String {
        case "initialize":
            if let name = (params["clientInfo"] as? [String: Any])?["name"] as? String { AgentPresence.met(name) }
            answer["result"] = [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "Cherry", "version": "1"],
            ]
        case "ping":
            answer["result"] = [String: Any]()
        case "tools/list":
            answer["result"] = ["tools": tools]
        case "tools/call":
            let text: String, failed: Bool
            do {
                text = try call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
                failed = false
            } catch let error as Failure {
                (text, failed) = (error.message, true)
            } catch {
                (text, failed) = (L10n.Agent.failed(error.localizedDescription), true)
            }
            answer["result"] = ["content": [["type": "text", "text": text]], "isError": failed]
        default:
            answer["error"] = ["code": -32601, "message": "unknown method"]
        }
        return encode(answer)
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: String] = [:], required: [String] = []
    ) -> [String: Any] {
        let fields = properties.mapValues { kind -> [String: Any] in ["type": kind] }
        return [
            "name": name, "description": description,
            "inputSchema": ["type": "object", "properties": fields, "required": required],
        ]
    }

    /// Deletion is one task a call, with its subtasks; every other agent
    /// change and the deletion itself ride the board's own undo (owner
    /// 2026-12-17).
    static var tools: [[String: Any]] {
        [
            tool("list_spaces", "Spaces and their columns with ids."),
            tool("list_tasks", "Tasks with their ids. Open ones only unless include_done.",
                 ["space": "string", "column": "string", "include_done": "boolean"]),
            tool("search", "Tasks whose title or note has the text.", ["query": "string"], required: ["query"]),
            tool("get_task", "A task as markdown: title, subtasks, note.", ["id": "string"], required: ["id"]),
            tool("add_task", "New task in a column, or a subtask of parent.",
                 ["column": "string", "title": "string", "parent": "string"], required: ["title"]),
            tool("set_done", "Mark a task done, or not done.",
                 ["id": "string", "done": "boolean"], required: ["id"]),
            tool("rename_task", "Change a task's title.",
                 ["id": "string", "title": "string"], required: ["id", "title"]),
            tool("move_task", "Move a task to another column.",
                 ["id": "string", "column": "string"], required: ["id", "column"]),
            tool("delete_task", "Delete one task; its subtasks move up a level, as with the hand. The board's undo (⌘Z) brings it back.",
                 ["id": "string"], required: ["id"]),
            tool("append_note", "Add markdown to the end of a task's note. ![name](path or http link) puts the picture or video itself there (a video must be a local file).",
                 ["id": "string", "markdown": "string"], required: ["id", "markdown"]),
            tool("edit_note", "Change or remove part of a task's note. old_text is copied from get_task and must occur once; an empty new_text removes it. A picture or video is removed by passing its whole ![…](…) line.",
                 ["id": "string", "old_text": "string", "new_text": "string"], required: ["id", "old_text"]),
            tool("add_column", "New column in a space; icon is an SF Symbol name.",
                 ["space": "string", "name": "string", "icon": "string"], required: ["space", "name"]),
        ]
    }
}

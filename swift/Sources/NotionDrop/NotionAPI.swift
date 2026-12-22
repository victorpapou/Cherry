import Foundation
import Security

/// A task as it leaves for Notion: a to-do with its subtasks inside.
public struct NotionTask: Equatable, Sendable {
    var title: String
    var done: Bool
    var children: [NotionTask] = []

    /// A subtree's rows, the root first, by their depth.
    public static func tree(_ rows: ArraySlice<(title: String, done: Bool, depth: Int)>) -> [NotionTask] {
        guard let level = rows.first?.depth else { return [] }
        var out: [NotionTask] = [], at = rows.startIndex
        while at < rows.endIndex {
            let end = rows[(at + 1)...].firstIndex { $0.depth <= level } ?? rows.endIndex
            out.append(NotionTask(title: rows[at].title, done: rows[at].done, children: tree(rows[(at + 1)..<end])))
            at = end
        }
        return out
    }

    /// Notion takes at most 2000 characters in one piece of text.
    var block: [String: Any] {
        var pieces: [String] = [], rest = title[...]
        while !rest.isEmpty {
            pieces.append(String(rest.prefix(1000)))
            rest = rest.dropFirst(1000)
        }
        return ["type": "to_do", "to_do": [
            "checked": done,
            "rich_text": pieces.map { ["type": "text", "text": ["content": $0]] as [String: Any] },
        ] as [String: Any]]
    }
}

/// Where a new block goes: in which parent and after which of its blocks.
struct NotionPlace: Equatable, Sendable {
    enum Position: Equatable, Sendable { case start, end, after(String) }
    var parent: String
    var position: Position
}

/// The page's blocks in reading order.
struct NotionBlock: Equatable, Sendable {
    var id: String
    var parent: String
    var kind: String = "paragraph"
    var text: String

    /// The block the screen's words point at. Nothing known below and above:
    /// `nil`.
    static func place(_ spot: NotionSpot, in blocks: [NotionBlock], page: String) -> NotionPlace? {
        let texts = blocks.map { plain($0.text) }
        let above = spot.above.map(plain).filter { !$0.isEmpty }
        let below = spot.below.map(plain).filter { !$0.isEmpty }
        // A bold word stands apart on the screen: a part of a block counts,
        // unless it is too short to tell anything.
        func same(_ word: String, _ index: Int) -> Bool {
            texts.indices.contains(index)
                && (texts[index] == word || word.count >= 3 && texts[index].contains(word))
        }
        func score(_ index: Int, _ rank: Int) -> Int {
            let before = above.dropFirst(rank + 1).prefix(4).filter { word in
                (index - 4...index).contains { same(word, $0) }
            }.count
            let after = below.prefix(4).filter { word in (index + 1...index + 5).contains { same(word, $0) } }.count
            // The very next one under the mouse tells twins apart best.
            let next = below.first.map { same($0, index + 1) } == true ? 3 : 0
            return before + after + next
        }
        for (rank, word) in above.prefix(40).enumerated() {
            let found = blocks.indices.filter { same(word, $0) }
            guard let best = found.max(by: { score($0, rank) < score($1, rank) }) else { continue }
            let block = blocks[best]
            // Between a block and what is inside it: first inside.
            if let next = blocks.indices.contains(best + 1) ? blocks[best + 1] : nil, next.parent == block.id,
               below.first.map({ same($0, best + 1) }) == true {
                return NotionPlace(parent: block.id, position: .start)
            }
            return NotionPlace(after: block, in: blocks)
        }
        // Over the first block: under the title.
        let leading = below.prefix(6).contains { word in (0..<min(3, blocks.count)).contains { same(word, $0) } }
        return leading ? NotionPlace(parent: page, position: .start) : nil
    }

    private static func plain(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension NotionPlace {
    /// After the block; a table's row takes no to-do beside it, its table does.
    init(after block: NotionBlock, in blocks: [NotionBlock]) {
        var block = block
        if block.kind == "table_row", let table = blocks.first(where: { $0.id == block.parent }) { block = table }
        self.init(parent: block.parent, position: .after(block.id))
    }
}

/// Notion's own API, with the owner's personal token.
public struct NotionAPI: Sendable {
    public enum Failure: Error, Equatable { case token, page, other }

    let token: String
    var session: URLSession = .shared

    public init(token: String) { self.token = token }

    init(token: String, session: URLSession) {
        self.token = token
        self.session = session
    }

    /// Puts the tasks at the spot; the page's end when the place is unclear.
    public func send(_ tasks: [NotionTask], to spot: NotionSpot) async throws {
        var last: Error = Failure.page, readable: String?
        for page in spot.pages {
            do {
                if spot.above.isEmpty, spot.below.isEmpty {
                    return try await add(tasks, at: NotionPlace(parent: page, position: .end))
                }
                let blocks = try await blocks(of: page)
                if let place = NotionBlock.place(spot, in: blocks, page: page) { return try await add(tasks, at: place) }
                readable = readable ?? page
            } catch Failure.page {
                last = Failure.page
            }
        }
        guard let readable else { throw last }
        try await add(tasks, at: NotionPlace(parent: readable, position: .end))
    }

    private func add(_ tasks: [NotionTask], at place: NotionPlace) async throws {
        var position = place.position
        // Notion takes a hundred at a time.
        for start in stride(from: 0, to: tasks.count, by: 100) {
            let part = Array(tasks[start..<min(start + 100, tasks.count)])
            var body: [String: Any] = ["children": part.map(\.block)]
            switch position {
            case .start: body["position"] = ["type": "start"]
            case .end: body["position"] = ["type": "end"]
            case .after(let id): body["position"] = ["type": "after_block", "after_block": ["id": id]] as [String: Any]
            }
            let made = try await call("PATCH", "blocks/\(place.parent)/children", body)["results"] as? [[String: Any]] ?? []
            let ids = made.compactMap { $0["id"] as? String }
            if let id = ids.last { position = .after(id) }
            for (task, id) in zip(part, ids) where !task.children.isEmpty {
                try await add(task.children, at: NotionPlace(parent: id, position: .end))
            }
        }
    }

    private func blocks(of page: String) async throws -> [NotionBlock] {
        var budget = 40
        return try await blocks(in: page, budget: &budget)
    }

    /// `budget` is how many requests are left: a page folded a hundred times
    /// is not read whole.
    private func blocks(in parent: String, budget: inout Int) async throws -> [NotionBlock] {
        var out: [NotionBlock] = [], cursor: String?
        repeat {
            budget -= 1
            let from = cursor.map { "&start_cursor=\($0)" } ?? ""
            let found = try await call("GET", "blocks/\(parent)/children?page_size=100\(from)")
            for block in found["results"] as? [[String: Any]] ?? [] {
                guard let id = block["id"] as? String, let kind = block["type"] as? String else { continue }
                out.append(NotionBlock(id: id, parent: parent, kind: kind, text: Self.text(block[kind])))
                if block["has_children"] as? Bool == true, !["child_page", "child_database"].contains(kind), budget > 0 {
                    out += try await blocks(in: id, budget: &budget)
                }
            }
            cursor = found["has_more"] as? Bool == true ? found["next_cursor"] as? String : nil
        } while cursor != nil && budget > 0
        return out
    }

    static func text(_ content: Any?) -> String {
        guard let content = content as? [String: Any] else { return "" }
        if let title = content["title"] as? String { return title }
        let cells = (content["cells"] as? [[[String: Any]]])?.flatMap { $0 }
        let words = cells ?? content["rich_text"] as? [[String: Any]] ?? content["caption"] as? [[String: Any]] ?? []
        return words.compactMap { $0["plain_text"] as? String }.joined(separator: cells == nil ? "" : " ")
    }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.notion.com/v1/\(path)")!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2026-12-01", forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        for attempt in 0..<3 {
            let (data, response) = try await session.data(for: request)
            let reply = response as? HTTPURLResponse
            switch reply?.statusCode ?? 0 {
            case 200..<300: return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            case 401: throw Failure.token
            case 403, 404: throw Failure.page
            case 429 where attempt < 2:
                let wait = reply?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 1
                try await Task.sleep(for: .seconds(min(wait, 10)))
            default: throw Failure.other
            }
        }
        throw Failure.other
    }
}

/// The personal token, in the login keychain only.
public enum NotionToken {
    private static var place: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.viktor.cherry.notion"]
    }

    public static func read() -> String? {
        var query = place, found: CFTypeRef?
        query[kSecReturnData as String] = true
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Empty: forgotten.
    @discardableResult public static func save(_ token: String) -> Bool {
        SecItemDelete(place as CFDictionary)
        guard !token.isEmpty else { return true }
        var item = place
        item[kSecValueData as String] = Data(token.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

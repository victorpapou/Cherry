import Foundation
import XCTest

@testable import NotionDrop

/// Owner 2026-12-22: a task let go over Notion lands where it was dropped.
final class NotionTests: XCTestCase {
    private let page = "0123456789abcdef0123456789abcdef"

    private func block(_ id: String, _ text: String, in parent: String? = nil, kind: String = "paragraph") -> NotionBlock {
        NotionBlock(id: id, parent: parent ?? page, kind: kind, text: text)
    }

    private func place(_ above: [String], _ below: [String], _ blocks: [NotionBlock]) -> NotionPlace? {
        NotionBlock.place(NotionSpot(pages: [page], above: above, below: below), in: blocks, page: page)
    }

    func test_the_page_is_read_from_the_address() {
        func ids(_ address: String) -> [String] { NotionWindow.pages(in: URL(string: address)!) }
        XCTAssertEqual(ids("https://www.notion.so/team/My-page-\(page)?pvs=4"), [page])
        XCTAssertEqual(ids("https://www.notion.so/01234567-89ab-cdef-0123-456789abcdef"), [page])
        let peek = String(repeating: "a", count: 32)
        XCTAssertEqual(ids("https://www.notion.so/\(page)?v=1&p=\(peek)&pm=s"), [peek, page])
        XCTAssertEqual(ids("https://www.notion.so/login"), [])
    }

    func test_the_task_lands_after_the_line_above_the_mouse() {
        let blocks = [block("a", "First"), block("b", "Second line"), block("c", "Third")]
        XCTAssertEqual(place(["Second line", "First"], ["Third"], blocks), .init(parent: page, position: .after("b")))
        // A bold word stands apart on the screen.
        XCTAssertEqual(place(["line", "First"], ["Third"], blocks), .init(parent: page, position: .after("b")))
    }

    func test_of_two_equal_lines_the_neighbours_choose() {
        let blocks = [
            block("a", "Morning"), block("b", "Call"), block("c", "Run"),
            block("d", "Evening"), block("e", "Call"), block("f", "Read"),
        ]
        XCTAssertEqual(place(["Call", "Evening"], ["Read"], blocks)?.position, .after("e"))
        XCTAssertEqual(place(["Call", "Morning"], ["Run"], blocks)?.position, .after("b"))
    }

    func test_nested_lines_keep_their_parent() {
        let blocks = [block("a", "Parent"), block("b", "Child", in: "a"), block("c", "After")]
        XCTAssertEqual(place(["Child", "Parent"], ["After"], blocks), .init(parent: "a", position: .after("b")))
        XCTAssertEqual(place(["Parent"], ["Child", "After"], blocks), .init(parent: "a", position: .start))
    }

    func test_a_table_row_puts_it_after_the_table() {
        let blocks = [block("t", "", kind: "table"), block("r", "One Two", in: "t", kind: "table_row")]
        XCTAssertEqual(place(["Two"], [], blocks), .init(parent: page, position: .after("t")))
    }

    func test_over_the_first_line_is_the_start_and_strange_words_are_nowhere() {
        let blocks = [block("a", "First"), block("b", "Second")]
        XCTAssertEqual(place(["Title"], ["First", "Second"], blocks), .init(parent: page, position: .start))
        XCTAssertNil(place(["Title"], ["Other"], blocks))
    }

    func test_columns_are_told_apart_by_the_side() {
        let words = [
            (text: "left", frame: CGRect(x: 100, y: 100, width: 40, height: 20)),
            (text: "right", frame: CGRect(x: 500, y: 90, width: 40, height: 20)),
        ]
        XCTAssertEqual(NotionWindow.nearest(words, to: CGPoint(x: 520, y: 130)).first, "right")
        XCTAssertEqual(NotionWindow.nearest(words, to: CGPoint(x: 200, y: 130)).first, "left")
    }

    func test_subtasks_go_inside_their_task() {
        let rows = [("a", false, 1), ("b", true, 2), ("c", false, 3), ("d", false, 2)].map {
            (title: $0.0, done: $0.1, depth: $0.2)
        }
        XCTAssertEqual(NotionTask.tree(rows[...]), [
            NotionTask(title: "a", done: false, children: [
                NotionTask(title: "b", done: true, children: [NotionTask(title: "c", done: false)]),
                NotionTask(title: "d", done: false),
            ]),
        ])
    }

    /// Notion itself, played by a stub.
    func test_the_requests_make_to_dos_at_the_place() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NotionStub.self]
        NotionStub.asked = []
        let api = NotionAPI(token: "test", session: URLSession(configuration: config))
        try await api.send(
            [NotionTask(title: "Task", done: true, children: [NotionTask(title: "Sub", done: false)])],
            to: NotionSpot(pages: [page], above: ["First"], below: ["Second"])
        )
        XCTAssertEqual(NotionStub.asked.map(\.path), [
            "GET /v1/blocks/\(page)/children", "PATCH /v1/blocks/\(page)/children", "PATCH /v1/blocks/new/children",
        ])
        let body = NotionStub.asked[1].body
        XCTAssertEqual((body["position"] as? [String: Any])?["after_block"] as? [String: String], ["id": "a"])
        let made = (body["children"] as? [[String: Any]])?.first?["to_do"] as? [String: Any]
        XCTAssertEqual(made?["checked"] as? Bool, true)
    }
}

private final class NotionStub: URLProtocol {
    nonisolated(unsafe) static var asked: [(path: String, body: [String: Any])] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.asked.append((request.httpMethod! + " " + request.url!.path, body))
        func line(_ id: String, _ text: String) -> [String: Any] {
            ["id": id, "type": "paragraph", "has_children": false, "paragraph": ["rich_text": [["plain_text": text]]]]
        }
        let results = request.httpMethod == "GET" ? [line("a", "First"), line("b", "Second")] : [["id": "new"]]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["results": results]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

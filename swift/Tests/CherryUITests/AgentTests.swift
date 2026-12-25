import Foundation
import XCTest
import YattFFIBindings
@testable import CherryApp

@MainActor
final class AgentTests: XCTestCase {
    private func call(_ tools: AgentTools, _ name: String, _ arguments: [String: Any] = [:]) throws -> Any {
        let text = try tools.call(name, arguments)
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
    }

    private func id(_ value: Any) -> String { (value as? [String: Any])?["id"] as? String ?? "" }

    func test_an_agent_makes_marks_moves_writes_and_deletes_one_task_a_call() throws {
        let store = SharedBoardFixture.store
        let tools = AgentTools(store: store)
        let home = store.currentSpace
        try store.createSpace(name: "агент")
        let space = store.currentSpace
        store.selectSpace(home)
        defer { try? store.deleteSpace(space) }

        // A space other than the open one.
        let column = id(try call(tools, "add_column", ["space": space, "name": "Идеи", "icon": "nope"]))
        XCTAssertEqual(store.currentSpace, home)
        let task = id(try call(tools, "add_task", ["column": column, "title": "Позвонить"]))
        let child = id(try call(tools, "add_task", ["title": "набрать номер", "parent": task]))
        XCTAssertFalse(child.isEmpty)
        _ = try call(tools, "append_note", ["id": task, "markdown": "первая строка"])
        _ = try call(tools, "append_note", ["id": task, "markdown": "вторая строка"])
        let page = try XCTUnwrap(try call(tools, "get_task", ["id": task]) as? String)
        XCTAssertTrue(page.contains("первая строка") && page.contains("вторая строка"), page)
        XCTAssertTrue(page.contains("набрать номер"), page)
        _ = try call(tools, "rename_task", ["id": task, "title": "Позвонить маме"])
        _ = try call(tools, "set_done", ["id": child])
        let open = try XCTUnwrap(try call(tools, "list_tasks", ["space": space]) as? [[String: Any]])
        XCTAssertEqual(open.compactMap { $0["title"] as? String }, ["Позвонить маме"])
        let found = try XCTUnwrap(try call(tools, "search", ["query": "вторая"]) as? [[String: Any]])
        XCTAssertEqual(found.compactMap { $0["id"] as? String }, [task])
        let columns = try XCTUnwrap(store.spaces.first { $0.id == space }).columns
        _ = try call(tools, "move_task", ["id": task, "column": columns[0].id.value])
        XCTAssertTrue(store.core.snapshot(column: columns[0].id).contains { $0.taskId == task })

        // Deletion: one task a call; the subtask moves up a level, as with
        // the hand. Undo is the board's own history (owner 2026-12-17).
        XCTAssertThrowsError(try call(tools, "delete_task", ["id": "нет"]))
        try call(tools, "delete_task", ["id": task])
        let left = try XCTUnwrap(try call(tools, "list_tasks", ["space": space, "include_done": true]) as? [[String: Any]])
        XCTAssertEqual(left.compactMap { $0["title"] as? String }, ["набрать номер"], "the subtask is promoted, not lost")
        try call(tools, "delete_task", ["id": id(left[0])])
        let gone = try XCTUnwrap(try call(tools, "list_tasks", ["space": space, "include_done": true]) as? [[String: Any]])
        XCTAssertTrue(gone.isEmpty)
        XCTAssertThrowsError(try call(tools, "delete_task", ["id": task]), "gone is gone")
    }

    func test_an_agent_puts_a_picture_inside_the_note() throws {
        let store = SharedBoardFixture.store
        let tools = AgentTools(store: store)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString).png")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        try XCTUnwrap(Data(base64Encoded: png)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let column = try XCTUnwrap(store.spaces.first { $0.id == store.currentSpace }?.columns.first).id.value
        let task = id(try call(tools, "add_task", ["column": column, "title": "с картинкой"]))
        defer { _ = try? call(tools, "delete_task", ["id": task]) }

        _ = try call(tools, "append_note", ["id": task, "markdown": "до\n![скрин](\(file.absoluteString))\nпосле"])
        let page = try XCTUnwrap(try call(tools, "get_task", ["id": task]) as? String)
        let order = ["до", "](../attachments/", "после"].compactMap { page.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.count, 3, page)
        XCTAssertEqual(order, order.sorted(), page)
        XCTAssertThrowsError(try call(tools, "append_note", ["id": task, "markdown": "хвост ![](/nope.png)"]))
        XCTAssertEqual(try call(tools, "get_task", ["id": task]) as? String, page, "a bad picture adds nothing")

        // One call is one step of undo.
        try store.dispatch([.undo])
        let undone = try XCTUnwrap(try call(tools, "get_task", ["id": task]) as? String)
        XCTAssertFalse(undone.contains("до") || undone.contains("после") || undone.contains("attachments"), undone)
    }

    func test_the_socket_answers_and_the_protocol_holds_without_the_app() throws {
        let line = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_spaces"}}"#.utf8)
        let off = AgentProtocol.reply(to: line) { _, _ in throw AgentProtocol.Failure(AgentProtocol.closed) }
        XCTAssertTrue(String(decoding: try XCTUnwrap(off), as: UTF8.self).contains("\"isError\":true"))
        XCTAssertNil(AgentProtocol.reply(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) { _, _ in "" })

        let path = "/tmp/cherry-\(UUID().uuidString.prefix(8)).sock"
        let server = try XCTUnwrap(AgentSocket(path: path) { line in
            AgentProtocol.reply(to: line) { name, _ in name }
        })
        defer { server.stop() }
        let answered = expectation(description: "answer")
        DispatchQueue.global().async {
            let answer = AgentSocket.ask(line, path: path).map { String(decoding: $0, as: UTF8.self) }
            XCTAssertTrue(answer?.contains("list_spaces") == true, answer ?? "nil")
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
    }

    func test_the_port_answers_an_agent_and_turns_a_browser_away() throws {
        let port = UInt16.random(in: 20_000..<30_000)
        let server = try XCTUnwrap(AgentHTTP(port: port) { line in
            AgentProtocol.reply(to: line) { name, _ in name }
        })
        defer { server.stop() }
        for (origin, status) in [(nil, 200), ("https://evil.example", 403)] as [(String?, Int)] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
            request.httpMethod = "POST"
            request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
            if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
            let answered = expectation(description: "answer")
            URLSession.shared.dataTask(with: request) { data, response, error in
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status, "\(String(describing: error))")
                if status == 200 {
                    XCTAssertTrue(String(decoding: data ?? Data(), as: UTF8.self).contains("list_spaces"))
                }
                answered.fulfill()
            }.resume()
            wait(for: [answered], timeout: 5)
        }
    }
}

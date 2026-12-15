import AppKit
import XCTest

@testable import YattApp

@MainActor
final class ReleaseHistoryTests: XCTestCase {
    /// The ISO date GitHub sends becomes the Russian day.
    func test_date_readsTheRussianDay() {
        XCTAssertEqual(
            ReleaseHistoryController.date(of: "2026-12-15T18:50:12Z"),
            "15 декабря 2026"
        )
        XCTAssertEqual(ReleaseHistoryController.date(of: nil), "")
        XCTAssertEqual(ReleaseHistoryController.date(of: "not a date"), "")
    }

    /// The release's own name stands first; the tag covers for it, without
    /// the «v».
    func test_title_prefersTheNameAndStripsTheTag() {
        XCTAssertEqual(
            ReleaseHistoryController.title(of: .init(
                name: "Yatt 0.2.5", tagName: "v0.2.5", publishedAt: nil, body: ""
            )),
            "Yatt 0.2.5"
        )
        XCTAssertEqual(
            ReleaseHistoryController.title(of: .init(
                name: "", tagName: "v0.2.5", publishedAt: nil, body: ""
            )),
            "0.2.5"
        )
    }

    /// The notes keep their lines and lose the markdown's emphasis marks.
    func test_notes_keepTheLinesAndLoseTheMarks() {
        XCTAssertEqual(
            ReleaseHistoryController.notes(of: .init(
                name: nil, tagName: "v0.2.5", publishedAt: nil,
                body: "\nПлавка ложится на **весь** айтем.\n\nВторая строка.\n"
            )),
            "Плавка ложится на весь айтем.\nВторая строка."
        )
        XCTAssertEqual(
            ReleaseHistoryController.notes(of: .init(name: nil, tagName: "v0.2.5", publishedAt: nil, body: "")),
            ""
        )
    }

    /// The whole history: an empty release takes no room, so its piece has
    /// only what it has.
    func test_lines_leavesEmptyPiecesEmpty() {
        let lines = ReleaseHistoryController.lines(of: [
            .init(name: "Yatt 0.2.5", tagName: "v0.2.5", publishedAt: "2026-12-15T18:50:12Z", body: "Одна строка."),
            .init(name: nil, tagName: "v0.2.4", publishedAt: nil, body: ""),
        ])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].heading, "Yatt 0.2.5")
        XCTAssertEqual(lines[0].date, "15 декабря 2026")
        XCTAssertEqual(lines[0].notes, "Одна строка.")
        XCTAssertEqual(lines[1].heading, "0.2.4")
        XCTAssertTrue(lines[1].date.isEmpty)
        XCTAssertTrue(lines[1].notes.isEmpty)
    }
}

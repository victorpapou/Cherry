import XCTest
@testable import YattApp

final class CommandPaletteTests: XCTestCase {
    private let items = [
        PaletteItem(kind: .command, title: "Настройки…"),
        PaletteItem(kind: .task, title: "Починить ёлку"),
        PaletteItem(kind: .task, title: "Ёлка: купить"),
        PaletteItem(kind: .note, title: "Дом", body: "в заметке лежит рецепт пирога"),
    ]

    private func titles(_ query: String) -> [String] {
        PaletteSearch.sections(items, query: query).flatMap { $0.items.map(\.title) }
    }

    func testEmptyQueryShowsCommandsOnly() {
        XCTAssertEqual(titles("  "), ["Настройки…"])
    }

    func testYoIsFoundByYeAndPrefixGoesFirst() {
        XCTAssertEqual(titles("елк"), ["Ёлка: купить", "Починить ёлку"])
    }

    func testEveryWordMustMatch() {
        XCTAssertEqual(titles("купить елка"), ["Ёлка: купить"])
        XCTAssertEqual(titles("купить стол"), [])
    }

    func testNoteIsFoundByItsWordsAndShowsThem() {
        let found = PaletteSearch.sections(items, query: "рецепт")
        XCTAssertEqual(found.map(\.kind), [.note])
        XCTAssertEqual(found.first?.items.first?.detail.contains("рецепт пирога"), true)
    }
}

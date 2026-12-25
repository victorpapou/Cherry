import XCTest
@testable import CherryApp

final class SettingsSyncTests: XCTestCase {
    private func settings(_ theme: String) -> SyncedSettings {
        SyncedSettings(
            theme: theme, accent: "system", treeStyle: "corner", phaseSound: true, autoMoveDone: true,
            workingColumn: "in_progress", workSecs: 1500, shortBreakSecs: 300, longBreakSecs: 900,
            longBreakEvery: 4, autoStartBreaks: true, autoStartWork: false
        )
    }

    /// A file from a version without the icon still reads, and says nothing of it.
    func test_a_file_without_the_icon_still_reads() throws {
        let data = try JSONEncoder().encode(settings("dark"))
        XCTAssertNil(try JSONDecoder().decode(SyncedSettings.self, from: data).appIcon)
    }

    func test_the_side_that_changed_wins() {
        let (a, b) = (settings("light"), settings("dark"))
        XCTAssertEqual(SettingsMerge.decide(file: nil, here: a, last: nil), .write(a))
        XCTAssertEqual(SettingsMerge.decide(file: b, here: a, last: nil), .take(b))
        XCTAssertEqual(SettingsMerge.decide(file: b, here: a, last: a), .take(b))
        XCTAssertEqual(SettingsMerge.decide(file: a, here: b, last: a), .write(b))
        XCTAssertEqual(SettingsMerge.decide(file: a, here: a, last: a), .none)
    }
}

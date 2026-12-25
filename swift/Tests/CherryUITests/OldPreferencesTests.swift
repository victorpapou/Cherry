import XCTest
@testable import CherryApp

final class OldPreferencesTests: XCTestCase {
    func test_the_settings_survive_the_new_bundle_id() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        OldPreferences.adopt(["yatt.theme": "dark", "NSSplitView Subview Frames yatt.main.split": "f"], into: defaults)
        XCTAssertEqual(defaults.string(forKey: "cherry.theme"), "dark")
        XCTAssertEqual(defaults.string(forKey: "NSSplitView Subview Frames cherry.main.split"), "f")

        // Once only: a later launch keeps what was changed since.
        defaults.set("light", forKey: "cherry.theme")
        OldPreferences.adopt(["yatt.theme": "dark"], into: defaults)
        XCTAssertEqual(defaults.string(forKey: "cherry.theme"), "light")
    }
}

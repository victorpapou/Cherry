import XCTest
@testable import CherryApp

@MainActor
final class SettingsFileRenameTests: XCTestCase {
    func test_the_synced_settings_survive_the_rename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("Yatt/yatt.json")
        let new = root.appendingPathComponent("Cherry/Cherry.json")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: old)

        XCTAssertEqual(SettingsSync.renamed(from: old, to: new), new)
        XCTAssertEqual(try Data(contentsOf: new), Data("x".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path))
    }
}

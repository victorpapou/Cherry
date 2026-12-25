import XCTest
@testable import CherryApp

final class DataFolderTests: XCTestCase {
    private var support: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        support = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try files.removeItem(at: support) }

    private func make(_ path: String, _ text: String = "x") throws {
        let url = support.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func test_the_old_folder_moves_and_leaves_nothing() throws {
        try make("Yatt/settings.json")
        let url = DataFolder.resolve(in: support)
        XCTAssertEqual(read(url.appendingPathComponent("settings.json")), "x")
        XCTAssertFalse(files.fileExists(atPath: support.appendingPathComponent("Yatt").path))
    }

    func test_the_early_symlink_goes_and_the_data_stays() throws {
        try make("Cherry/settings.json")
        let link = support.appendingPathComponent("Yatt").path
        try files.createSymbolicLink(atPath: link, withDestinationPath: "Cherry")
        let url = DataFolder.resolve(in: support)
        XCTAssertNil(try? files.destinationOfSymbolicLink(atPath: link))
        XCTAssertEqual(read(url.appendingPathComponent("settings.json")), "x")
    }

    func test_an_older_build_cannot_hide_the_board() throws {
        try make("Cherry/settings.json", "mine")
        try make("Yatt/settings.json", "empty")
        let url = DataFolder.resolve(in: support)
        XCTAssertEqual(read(url.appendingPathComponent("settings.json")), "mine")
        XCTAssertTrue(files.fileExists(atPath: support.appendingPathComponent("Yatt/settings.json").path))
    }
}

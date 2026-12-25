import XCTest
@testable import CherryApp

final class OldBundleTests: XCTestCase {
    private var folder: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder.appendingPathComponent("Yatt.app"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try files.removeItem(at: folder) }

    private var old: URL { folder.appendingPathComponent("Yatt.app") }
    private var new: URL { folder.appendingPathComponent("Cherry.app") }

    func test_an_updated_app_takes_the_new_name() {
        XCTAssertEqual(OldBundle.rename(old, identifier: "com.viktor.cherry")?.path, new.path)
        XCTAssertFalse(files.fileExists(atPath: old.path))
    }

    func test_the_old_app_itself_is_left_alone() {
        XCTAssertNil(OldBundle.rename(old, identifier: "com.viktor.yatt"))
        XCTAssertTrue(files.fileExists(atPath: old.path))
    }

    func test_an_existing_cherry_is_never_overwritten() throws {
        try files.createDirectory(at: new, withIntermediateDirectories: true)
        XCTAssertNil(OldBundle.rename(old, identifier: "com.viktor.cherry"))
        XCTAssertTrue(files.fileExists(atPath: old.path))
    }
}

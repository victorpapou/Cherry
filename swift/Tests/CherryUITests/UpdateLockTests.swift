import XCTest
@testable import CherryApp

@MainActor
final class UpdateLockTests: XCTestCase {
    override func tearDown() {
        UpdateLock.refresh(build: 1, minimum: 0, isDev: false)
    }

    func testOldBuildLocksNewAndDevDoNot() {
        XCTAssertTrue(UpdateLock.shouldLock(build: 299, minimum: 300, isDev: false))
        XCTAssertFalse(UpdateLock.shouldLock(build: 300, minimum: 300, isDev: false))
        XCTAssertFalse(UpdateLock.shouldLock(build: 299, minimum: 300, isDev: true))
    }

    /// A typo in the release must not leave a lock no update can lift.
    func testMinimumNewerThanAnyBuildIsIgnored() {
        XCTAssertEqual(UpdateLock.minimum(declared: 400, newest: 300), 0)
        XCTAssertEqual(UpdateLock.minimum(declared: 300, newest: 300), 300)
    }

    /// Typed text is saved before the door shuts, not after.
    func testPendingEditsFlushBeforeTheLock() {
        var lockedAtFlush: Bool?
        UpdateLock.willLock = { lockedAtFlush = UpdateLock.locked }
        defer { UpdateLock.willLock = {} }
        UpdateLock.refresh(build: 1, minimum: 2, isDev: false)
        XCTAssertEqual(lockedAtFlush, false)
        XCTAssertFalse(UpdateLock.allowsEdit())
    }
}

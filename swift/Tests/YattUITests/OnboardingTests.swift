import AppKit
import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class OnboardingTests: XCTestCase {
    func testUserWithDataNeverSeesItByItself() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(Onboarding.mode(arguments: [], dataDir: dir.path, defaults: defaults), .first)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("columns"), withIntermediateDirectories: true)
        XCTAssertNil(Onboarding.mode(arguments: [], dataDir: dir.path, defaults: defaults))
        XCTAssertEqual(Onboarding.mode(arguments: ["--onboarding"], dataDir: dir.path, defaults: defaults), .fake)
        try FileManager.default.removeItem(at: dir)
        defaults.set(true, forKey: Onboarding.doneKey)
        XCTAssertNil(Onboarding.mode(arguments: [], dataDir: dir.path, defaults: defaults))
    }

    func testForwardAndBackWalkThePracticeBoard() {
        SharedBoardFixture.release()
        var ended: Bool?
        let onboarding = Onboarding(mode: .fake) { ended = $0 }
        onboarding.openPractice()
        func rows() -> [String] {
            ColumnId.all.flatMap { column in
                onboarding.store!.snapshot(column).map { "\($0.title)|\($0.depth)|\($0.done)" }
            }
        }
        let start = rows()
        var marks: [[String]] = []
        for step in Onboarding.Step.allCases {
            XCTAssertEqual(onboarding.step, step)
            marks.append(rows())
            onboarding.goNext()
        }
        XCTAssertNotNil(onboarding.more, "all five steps done leads to the last screen")
        XCTAssertTrue(rows().contains { $0.hasSuffix("true") }, "the last step ticked a task")
        onboarding.goBack()
        XCTAssertNil(onboarding.more)
        for index in stride(from: 3, through: 0, by: -1) {
            onboarding.goBack()
            XCTAssertEqual(rows(), marks[index], "back to step \(index) undoes what came after")
        }
        XCTAssertEqual(rows(), start)
        onboarding.skipAll()
        XCTAssertEqual(ended, true)
    }
}

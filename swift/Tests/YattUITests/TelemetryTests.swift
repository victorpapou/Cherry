import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class TelemetryTests: XCTestCase {
    func testCompletionCountsOnlyWhenATaskBecomesDone() {
        let open = Telemetry.events(for: .toggle(id: "a")) { _ in false }
        let reopened = Telemetry.events(for: .toggle(id: "a")) { _ in true }
        XCTAssertEqual(open.map(\.0), ["Task.completed"])
        XCTAssertTrue(reopened.isEmpty)
    }

    func testBatchDeleteCountsEveryTaskAndKeepsNoText() {
        let events = Telemetry.events(for: .batch(commands: [
            .delete(ids: ["a", "b"]), .rename(id: "a", title: "secret"),
        ])) { _ in false }
        XCTAssertEqual(events.map(\.0), ["Task.deleted"])
        XCTAssertEqual(events.map(\.1), [2])
    }
}

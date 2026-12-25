import XCTest
@testable import CherryApp

final class DayLogTests: XCTestCase {
    func test_time_is_cut_to_the_day_and_rounded() {
        let log = """
        {"type":"entry","task_id":"a","session_id":"1","started_at":"2026-12-12T23:50:00.5Z"}
        {"type":"entry","task_id":"a","session_id":"1","started_at":"2026-12-12T23:50:00.5Z","ended_at":"2026-12-13T00:12:00Z"}
        {"type":"entry","task_id":"b","session_id":"2","started_at":"2026-12-13T10:00:00Z"}
        garbage
        """
        let start = DayLog.date("2026-12-13T00:00:00Z")!
        let spent = DayLog.spent(
            log, on: DateInterval(start: start, duration: 86_400), now: DayLog.date("2026-12-13T10:02:00Z")!
        )
        XCTAssertEqual(spent, ["a": 720_000, "b": 120_000])
        XCTAssertEqual(DayLog.minutes(720_000, step: 5), 10)
        XCTAssertEqual(DayLog.minutes(120_000, step: 10), 10)
        XCTAssertEqual(DayLog.minutes(720_000, step: 0), 12)
    }
}

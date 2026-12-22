import UserNotifications
import XCTest

@testable import YattApp

final class NotificationBlockedTests: XCTestCase {
    /// The pomodoro was silent and nothing said why.
    func testRefusedOrBannerlessIsBlocked() {
        XCTAssertTrue(PomodoroNotifications.blocked(.denied, alerts: .disabled))
        XCTAssertTrue(PomodoroNotifications.blocked(.authorized, alerts: .disabled))
        XCTAssertFalse(PomodoroNotifications.blocked(.authorized, alerts: .enabled))
        XCTAssertFalse(PomodoroNotifications.blocked(.notDetermined, alerts: .notSupported))
    }
}

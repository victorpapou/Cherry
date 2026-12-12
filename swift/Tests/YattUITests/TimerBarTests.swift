import AppKit
import XCTest

@testable import YattApp

@MainActor
final class TimerBarTests: XCTestCase {
    /// Every point across the island at rest goes to one of its buttons, and
    /// every click there counts.
    func test_every_point_of_the_island_clicks() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let bar = TimerBar()
        var hits: [String] = []
        bar.onPlay = { hits.append("play") }
        bar.onPomodoro = { hits.append("tomato") }
        bar.onMenu = { _ in hits.append("menu") }
        bar.frame = NSRect(x: 20, y: 20, width: bar.fittingWidth, height: TimerBar.height)
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(bar)
        content.layoutSubtreeIfNeeded()

        var x: CGFloat = 1
        var points = 0
        while x < bar.bounds.width {
            for y in [CGFloat(2), TimerBar.height / 2, TimerBar.height - 2] {
                let place = bar.convert(NSPoint(x: x, y: y), to: nil)
                let target = try XCTUnwrap(content.hitTest(place))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(
                        with: type, location: place, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1
                    ))
                    type == .leftMouseDown ? target.mouseDown(with: event) : target.mouseUp(with: event)
                }
                points += 1
            }
            x += 2
        }
        XCTAssertEqual(hits.count, points)
        XCTAssertEqual(Set(hits), ["play", "tomato", "menu"])
    }
}

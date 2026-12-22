import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

@MainActor
final class TimerBarTests: XCTestCase {
    /// Every point across each island at rest goes to one of its buttons, and
    /// every click there counts; the gap between them is not the timer's.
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
            // The stopwatch is as wide as the bar is high; then the group gap.
            if x >= TimerBar.height, x < TimerBar.height + Layout.buttonGap {
                XCTAssertNil(bar.hitTest(bar.convert(NSPoint(x: x, y: TimerBar.height / 2), to: content)))
                x += 2
                continue
            }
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

    /// Owner 2026-12-22: the footer's separate stopwatch and pomodoro
    /// buttons are one group, so their gap is the shared 6 pt button gap.
    func test_the_resting_timer_buttons_keep_the_group_gap() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let bar = TimerBar()
        bar.frame = NSRect(x: 20, y: 20, width: bar.fittingWidth, height: TimerBar.height)
        try XCTUnwrap(window.contentView).addSubview(bar)
        window.layoutIfNeeded()
        bar.layoutSubtreeIfNeeded()

        let islands = bar.subviews.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(islands.count, 2)
        XCTAssertEqual(
            islands[1].frame.minX - islands[0].frame.maxX,
            Layout.buttonGap,
            accuracy: 0.5
        )
    }

    /// The shared streaming press: pulled outside, the button is still held;
    /// only a release inside clicks (the «?» glass's rule, owner 2026-12-21).
    func test_press_hold_button_keeps_the_press_until_release() throws {
        let button = PressHoldButton(frame: NSRect(x: 20, y: 20, width: 36, height: 36))
        let target = ClickTarget()
        button.target = target
        button.action = #selector(ClickTarget.click)
        var holds: [Bool] = []
        button.onPressHoldChanged = { holds.append($0) }
        let window = try windowHosting(button)

        let inside = button.convert(NSPoint(x: 18, y: 18), to: nil)
        let outside = button.convert(NSPoint(x: 100, y: 18), to: nil)
        button.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        button.mouseDragged(with: try event(.leftMouseDragged, at: outside, window: window))
        XCTAssertTrue(button.isHighlighted)
        button.mouseUp(with: try event(.leftMouseUp, at: outside, window: window))
        XCTAssertFalse(button.isHighlighted)
        XCTAssertEqual(target.count, 0)

        button.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        button.mouseUp(with: try event(.leftMouseUp, at: inside, window: window))
        XCTAssertEqual(target.count, 1)
        XCTAssertEqual(holds, [true, false, true, false])
    }

    /// The NSButton-backed custom hovers (dots, close buttons, sheet
    /// buttons) keep the fill while the press is pulled outside, then take
    /// the pointer's real side at the release.
    func test_hover_hold_button_keeps_hover_while_pressed() throws {
        let button = ProbeHoldButton(frame: NSRect(x: 20, y: 20, width: 36, height: 36))
        let window = try windowHosting(button)
        let inside = button.convert(NSPoint(x: 18, y: 18), to: nil)
        let outside = button.convert(NSPoint(x: 100, y: 18), to: nil)

        button.mouseEntered(with: try event(.mouseMoved, at: inside, window: window))
        button.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        button.mouseExited(with: try event(.mouseMoved, at: outside, window: window))
        button.mouseDragged(with: try event(.leftMouseDragged, at: outside, window: window))
        XCTAssertTrue(button.hovered)
        XCTAssertTrue(button.isHighlighted)
        button.mouseUp(with: try event(.leftMouseUp, at: outside, window: window))
        XCTAssertFalse(button.hovered)
        XCTAssertFalse(button.isHighlighted)

        button.mouseEntered(with: try event(.mouseMoved, at: inside, window: window))
        button.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        button.mouseUp(with: try event(.leftMouseUp, at: inside, window: window))
        XCTAssertTrue(button.hovered)
    }

    /// The hand-drawn footer buttons follow the same rule through HoverView.
    func test_hover_view_keeps_hover_while_pressed() throws {
        let view = HoverView(frame: NSRect(x: 20, y: 20, width: 36, height: 36))
        var clicks = 0
        view.onClick = { clicks += 1 }
        let window = try windowHosting(view)
        let inside = view.convert(NSPoint(x: 18, y: 18), to: nil)
        let outside = view.convert(NSPoint(x: 100, y: 18), to: nil)

        view.mouseEntered(with: try event(.mouseMoved, at: inside, window: window))
        view.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        view.mouseExited(with: try event(.mouseMoved, at: outside, window: window))
        view.mouseDragged(with: try event(.leftMouseDragged, at: outside, window: window))
        XCTAssertTrue(view.hovered)
        XCTAssertTrue(view.pressed)
        view.mouseUp(with: try event(.leftMouseUp, at: outside, window: window))
        XCTAssertFalse(view.hovered)
        XCTAssertFalse(view.pressed)
        XCTAssertEqual(clicks, 0)

        view.mouseEntered(with: try event(.mouseMoved, at: inside, window: window))
        view.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
        view.mouseUp(with: try event(.leftMouseUp, at: inside, window: window))
        XCTAssertTrue(view.hovered)
        XCTAssertEqual(clicks, 1)
    }

    /// The two toolbar/footer NSButton paths are wired to the same hold:
    /// the search's hover shade and the bare pane buttons read the streaming
    /// press instead of the system's tracking-loop highlight.
    func test_search_and_bare_buttons_wire_hover_shade_to_press_hold() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 140),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = try XCTUnwrap(window.contentView)

        let search = SearchGlass()
        search.host.frame.origin = NSPoint(x: 10, y: 80)
        content.addSubview(search.host)
        let bare = BareButton(symbol: "xmark")
        bare.frame.origin = NSPoint(x: 10, y: 20)
        content.addSubview(bare)
        window.layoutIfNeeded()

        for root in [search.host, bare] {
            let button = try XCTUnwrap(first(PressHoldButton.self, in: root))
            let shade = try XCTUnwrap(first(HoverShade.self, in: root))
            let inside = button.convert(NSPoint(x: 12, y: 12), to: nil)
            let outside = button.convert(NSPoint(x: 120, y: 12), to: nil)
            button.mouseDown(with: try event(.leftMouseDown, at: inside, window: window))
            button.mouseDragged(with: try event(.leftMouseDragged, at: outside, window: window))
            XCTAssertTrue(button.isHighlighted)
            XCTAssertTrue(shade.pressing())
            button.mouseUp(with: try event(.leftMouseUp, at: outside, window: window))
            XCTAssertFalse(button.isHighlighted)
            XCTAssertFalse(shade.pressing())
        }
    }

    private final class ClickTarget: NSObject {
        var count = 0
        @objc func click() { count += 1 }
    }

    private final class ProbeHoldButton: HoverHoldButton {}

    private func windowHosting(_ view: NSView) throws -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        try XCTUnwrap(window.contentView).addSubview(view)
        window.layoutIfNeeded()
        return window
    }

    private func event(
        _ type: NSEvent.EventType, at location: NSPoint, window: NSWindow
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        ))
    }

    private func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let hit = view as? T { return hit }
        for subview in view.subviews {
            if let hit = first(type, in: subview) { return hit }
        }
        return nil
    }
}

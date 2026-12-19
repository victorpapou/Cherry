import AppKit
import XCTest
import YattUI

@testable import YattApp

/// Универсальные тосты (owner 2026-12-19): клик по ✕ пилюли закрывает тост,
/// а не открывает письмо — symbol-картинка выигрывала hit test, тап
/// проваливался в капсулу. Тапзона ✕ шире кнопки (6 pt, клип по капсуле).
/// Карточка держит свои кнопки; стопка дедуплицирует по id.
@MainActor
final class CrashToastTests: XCTestCase {
    private func makePill() -> ToastView {
        let view = ToastView(payload: Toast(
            id: "test.pill", title: "Приложение крашнулось? Нажми и расскажи нам!",
            close: true, onTap: nil
        ))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 30)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func makeCard() -> ToastView {
        let view = ToastView(payload: Toast(
            id: "test.card", title: "Приложение крашнулось? Нажми и расскажи нам!",
            actions: [
                .init(label: "Рассказать нам") { _ in },
                .init(label: "Не сейчас") { _ in },
            ],
            close: false, orientation: .vertical
        ))
        view.frame = NSRect(origin: .zero, size: view.plateSize)
        view.layoutSubtreeIfNeeded()
        return view
    }

    // MARK: Пилюля — клик по ✕

    private var pillClose: NSButton {
        var found: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { found = button }
            view.subviews.forEach(walk)
        }
        walk(makePill())
        return found!
    }

    private func pillHit(_ p: NSPoint) -> NSView? { makePill().hitTest(p) }

    func test_pill_close_frame_center_reaches_the_button() {
        let toast = makePill()
        var close: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { close = button }
            view.subviews.forEach(walk)
        }
        walk(toast)
        let f = close!.frame
        XCTAssertTrue(toast.hitTest(NSPoint(x: f.midX, y: f.midY)) is NSButton)
    }

    func test_pill_click_on_the_symbol_image_view_reaches_the_button_too() {
        let toast = makePill()
        var close: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { close = button }
            view.subviews.forEach(walk)
        }
        walk(toast)
        let f = close!.frame
        XCTAssertTrue(toast.hitTest(NSPoint(x: f.maxX - 2, y: f.maxY - 2)) is NSButton)
    }

    func test_pill_tap_zone_extends_beyond_the_button_frame() {
        let toast = makePill()
        var close: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { close = button }
            view.subviews.forEach(walk)
        }
        walk(toast)
        let f = close!.frame
        XCTAssertTrue(toast.hitTest(NSPoint(x: f.minX - 5, y: f.midY)) is NSButton)
        XCTAssertTrue(toast.hitTest(NSPoint(x: f.minX + 1, y: f.minY - 2)) is NSButton)
    }

    func test_pill_zone_does_not_reach_the_label_or_outside_the_capsule() {
        let toast = makePill()
        var close: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { close = button }
            view.subviews.forEach(walk)
        }
        walk(toast)
        let f = close!.frame
        XCTAssertFalse(toast.hitTest(NSPoint(x: f.minX - 10, y: f.midY)) is NSButton)
        XCTAssertNil(toast.hitTest(NSPoint(x: f.maxX + 6, y: f.midY)))
        XCTAssertNil(toast.hitTest(NSPoint(x: f.midX, y: toast.bounds.maxY + 2)))
    }

    func test_pill_tapping_the_close_dismisses() {
        let toast = makePill()
        var close: NSButton?
        func walk(_ view: NSView) {
            if let button = view as? NSButton { close = button }
            view.subviews.forEach(walk)
        }
        walk(toast)
        let gone = expectation(description: "dismissed")
        toast.dismissed = { gone.fulfill() }
        close!.performClick(nil)
        wait(for: [gone], timeout: 2)
    }

    func test_pill_tap_runs_on_tap() {
        var tapped = false
        let view = ToastView(payload: Toast(
            id: "t", title: "x", close: true, onTap: { _ in tapped = true }
        ))
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
        view.layoutSubtreeIfNeeded()
        // submit — клик: down, ап внутри капсулы.
        view.mouseDown(with: NSMouseEvent(at: NSPoint(x: 40, y: 15)))
        view.mouseUp(with: NSMouseEvent(at: NSPoint(x: 40, y: 15)))
        XCTAssertTrue(tapped)
    }

    // MARK: Карточка — действия внизу

    func test_card_has_its_actions_as_glass_buttons() {
        let view = makeCard()
        let buttons = view.actionButtons
        XCTAssertEqual(buttons.count, 2)
        // Кнопки в нижней части карточки, ряд по центру.
        let ys = buttons.map { $0.frame.minY }
        XCTAssertTrue(ys.allSatisfy { $0 < view.bounds.midY })
        let lefts = buttons.map { $0.frame.minX }
        XCTAssertEqual(lefts[0] + buttons[0].frame.width + 0, lefts[1])
        XCTAssertEqual(lefts[0], 0)
        XCTAssertEqual(buttons[0].frame.minY, 0)
    }

    func test_card_is_taller_than_the_pill() {
        XCTAssertGreaterThan(makeCard().plateSize.height, makePill().plateSize.height)
    }

    func test_card_click_does_not_tap_and_close_button_never_fires_mail() {
        // У карточки нет тапа по лицу: клик в слова ничего не делает.
        var tapped = false
        let view = ToastView(payload: Toast(
            id: "t", title: "x", actions: [.init(label: "b") { _ in }],
            close: false, onTap: { _ in tapped = true }, orientation: .vertical
        ))
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 72)
        view.layoutSubtreeIfNeeded()
        view.mouseDown(with: NSMouseEvent(at: NSPoint(x: 100, y: 20)))
        view.mouseUp(with: NSMouseEvent(at: NSPoint(x: 100, y: 20)))
        XCTAssertFalse(tapped)
    }

    func test_long_words_keep_the_toast_narrow() {
        let pill = makePill()
        pill.frame.size = pill.plateSize
        pill.layoutSubtreeIfNeeded()
        XCTAssertEqual(pill.plateSize.width, ToastView.maxWidth)
        XCTAssertEqual(pill.marquee?.scrolls, true)
        // Карточка складывает строку и растёт вверх, а не вширь.
        let card = makeCard()
        XCTAssertLessThanOrEqual(card.plateSize.width, 260)
        XCTAssertGreaterThan(card.plateSize.height, 80)
    }

    func test_growing_card_does_not_reflow_its_words() {
        let card = makeCard()
        card.frame.size = card.plateSize
        card.layoutSubtreeIfNeeded()
        let buttons = card.actionButtons.map(\.frame.size)
        card.frame.size = NSSize(width: 200, height: 30)
        card.layoutSubtreeIfNeeded()
        XCTAssertEqual(card.actionButtons.map(\.frame.size), buttons)
        XCTAssertEqual(buttons.first?.height, 30)
    }

    // MARK: Стопка

    func test_center_dedupes_by_id() {
        let host = NSView()
        let center = ToastCenter(host: host) { host.addSubview($0) }
        center.add(Toast(id: "one", title: "a", close: false))
        center.add(Toast(id: "one", title: "a", close: false))
        XCTAssertEqual(center.toasts.count, 1)
    }

    func test_center_keeps_the_max_and_drops_the_oldest() {
        let host = NSView()
        let center = ToastCenter(host: host) { host.addSubview($0) }
        center.max = 2
        center.add(Toast(id: "a", title: "a", close: false))
        center.add(Toast(id: "b", title: "b", close: false))
        center.add(Toast(id: "c", title: "c", close: false))
        XCTAssertEqual(center.toasts.count, 2)
        XCTAssertFalse(center.toasts.contains { $0.payload.id == "a" })
    }

    private func stack(windowed: Bool) -> ToastCenter {
        let host = FlippedHost(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        if windowed {
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            addTeardownBlock { @MainActor in window.close() }
        }
        let center = ToastCenter(host: host) { host.addSubview($0) }
        center.place(centerX: 400, anchorY: 500)
        center.add(Toast(
            id: "card", title: "A much longer card title here",
            actions: [.init(label: "ok") { _ in }], close: false, orientation: .vertical
        ))
        center.add(Toast(id: "pill", title: "b", close: false))
        let settled = expectation(description: "arrival settles")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        return center
    }

    /// В окне новый тост вставал с нулевым размером и летел из угла.
    func test_toasts_in_a_window_get_their_size_and_place() {
        let center = stack(windowed: true)
        let front = center.toasts[1]
        XCTAssertEqual(front.frame.size, front.plateSize)
        XCTAssertEqual(front.frame.maxY, 500)
        XCTAssertEqual(front.frame.midX, 400, accuracy: 0.5)
        XCTAssertEqual(front.alphaValue, 1)
    }

    /// Высокая карточка за пилюлей свешивалась под островок.
    func test_collapsed_stack_only_peeks_above_the_front_toast() {
        let center = stack(windowed: false)
        let behind = center.toasts[0], front = center.toasts[1]
        XCTAssertEqual(front.frame.maxY, 500)
        XCTAssertEqual(behind.frame.height, front.frame.height)
        XCTAssertEqual(behind.frame.minY, front.frame.minY - 10)
        XCTAssertEqual(behind.frame.width, front.frame.width - 16, accuracy: 0.5)
        XCTAssertTrue(behind.behind)
    }

    /// По ховеру свежий тост прыгал наверх.
    func test_expanded_stack_keeps_the_newest_on_the_anchor() {
        let center = stack(windowed: false)
        center.expanded = true
        center.place(centerX: 400, anchorY: 500)
        let older = center.toasts[0], front = center.toasts[1]
        XCTAssertEqual(front.frame.maxY, 500)
        XCTAssertEqual(older.frame.maxY, front.frame.minY - 6)
        XCTAssertEqual(older.frame.size, older.plateSize)
        XCTAssertFalse(older.behind)
    }

    func test_center_removes_on_dismiss() {
        let host = NSView()
        let center = ToastCenter(host: host) { host.addSubview($0) }
        center.add(Toast(id: "one", title: "a", close: false))
        let view = center.toasts[0]
        view.leave()
        let gone = expectation(description: "removed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { gone.fulfill() }
        wait(for: [gone], timeout: 2)
        XCTAssertTrue(center.toasts.isEmpty)
    }
}

private final class FlippedHost: NSView {
    override var isFlipped: Bool { true }
}

/// Событие мыши в координатах окна — для кликов по вью без окна.
@MainActor
private func NSMouseEvent(at point: NSPoint) -> NSEvent {
    NSEvent.mouseEvent(
        with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    )!
}

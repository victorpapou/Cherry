import AppKit
import SwiftUI
import YattUI

/// The space swipe shown in settings: a little board pulled past its end,
/// the real sign filling, popping and going, over and over.
struct SwipeDemo: NSViewRepresentable {
    let on: Bool

    func makeNSView(context: Context) -> SwipeDemoView { SwipeDemoView() }
    func updateNSView(_ view: SwipeDemoView, context: Context) { view.on = on }
}

final class SwipeDemoView: NSView {
    var on = true {
        didSet { if on != oldValue { rest() } }
    }
    private let sign = SwipeSign()
    private var timer: Timer?
    private var armed = false
    private var shift: CGFloat = 0
    /// Which of the two pretend spaces is in view.
    private var count = 0
    /// How far the finger has pulled: negative is on to the next space.
    private var over: CGFloat = 0
    /// The side the board last gave to.
    private var forward = true
    private var held: CGFloat?
    private var played = false
    private let target = SwipeTarget(icon: "house.fill", color: .systemOrange)

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(sign)
        sign.show(target, part: 0, appear: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 120) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Shows itself once; after that it is the person's to pull.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rest()
        guard window != nil, on, !played, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        played = true
        animate(1.6) { [weak self] t in
            // Wait, pull, hold.
            self?.pulled(-SwipeScrollView.pull * Self.ease((t - 0.4) / 0.9))
        } done: { [weak self] in
            self?.letGo()
        }
    }

    private static func ease(_ x: Double) -> CGFloat {
        let x = min(max(x, 0), 1)
        return CGFloat(x * x * (3 - 2 * x))
    }

    private func rest() {
        timer?.invalidate()
        timer = nil
        held = nil
        pulled(0)
    }

    private func animate(
        _ length: Double, step: @escaping @MainActor (Double) -> Void, done: @escaping @MainActor () -> Void = {}
    ) {
        timer?.invalidate()
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let t = Date().timeIntervalSince(start)
                step(min(t, length))
                guard t >= length else { return }
                self?.timer?.invalidate()
                self?.timer = nil
                done()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The board and the sign for a pull of `value`.
    private func pulled(_ value: CGFloat) {
        over = value
        if value != 0 { forward = value < 0 }
        let part = min(abs(value) / SwipeScrollView.pull, 1)
        shift = (value < 0 ? -1 : 1) * min(abs(value) * 0.15, 28)
        place(part: part, appear: min(part / 0.3, 1))
        if (part >= 1) != armed {
            armed = part >= 1
            // Felt only under the hand, not while it shows itself.
            if timer == nil {
                NSHapticFeedbackManager.defaultPerformer.perform(
                    armed ? .levelChange : .alignment, performanceTime: .now
                )
            }
            if armed { sign.pop() }
        }
    }

    private func place(part: CGFloat, appear: CGFloat) {
        let size = SwipeSign.size, inset = 8 + 8 * min(part / 0.3, 1)
        sign.frame = NSRect(
            x: forward ? bounds.maxX - size - inset : inset, y: bounds.midY - size / 2, width: size, height: size
        )
        sign.show(target, part: part, appear: appear)
        needsDisplay = true
    }

    /// Far enough: the board leaves and the neighbour comes in. Not: back.
    private func letGo() {
        let from = shift, value = over, way: CGFloat = forward ? -1 : 1
        guard armed else {
            animate(0.25) { [weak self] t in self?.pulled(value * (1 - Self.ease(t / 0.25))) }
            return
        }
        armed = false
        over = 0
        animate(0.55) { [weak self] t in
            guard let self else { return }
            let turn = Self.ease(t / 0.55)
            shift = from + (way * bounds.width - from) * turn
            place(part: 1, appear: 1 - Self.ease(t / 0.3))
        } done: { [weak self] in
            guard let self else { return }
            count += 1
            shift = 0
            place(part: 0, appear: 0)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let sideways = abs(event.scrollingDeltaX) > 1.5 * abs(event.scrollingDeltaY)
        guard on, event.momentumPhase.isEmpty, event.hasPreciseScrollingDeltas else {
            return super.scrollWheel(with: event)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            if over != 0, held == nil { letGo() }
            return super.scrollWheel(with: event)
        }
        guard sideways || over != 0 && timer == nil else { return super.scrollWheel(with: event) }
        // The show gives way to the hand.
        if timer != nil { rest() }
        pulled(over + event.scrollingDeltaX)
    }

    override func mouseDown(with event: NSEvent) {
        guard on else { return }
        rest()
        held = event.locationInWindow.x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let held else { return }
        // A mouse has less room than two fingers.
        pulled((event.locationInWindow.x - held) * 2)
    }

    override func mouseUp(with event: NSEvent) {
        guard held != nil else { return }
        held = nil
        letGo()
    }

    override func draw(_ dirtyRect: NSRect) {
        board(count % 2, at: shift)
        // The neighbour follows the one leaving.
        board((count + 1) % 2, at: shift + (forward ? bounds.width : -bounds.width))
    }

    /// Columns as the board draws them: a rule under the heads, rules
    /// between, rows of a box and a line.
    private func board(_ kind: Int, at x: CGFloat) {
        let column = bounds.width / 3, head = bounds.maxY - 30
        NSColor.separatorColor.setFill()
        NSRect(x: x, y: head, width: bounds.width, height: 1).fill()
        let rows = kind == 0 ? [[46, 34, 40], [52, 30], [38]] : [[30], [44, 50, 28], [48, 36]]
        for (index, lengths) in rows.enumerated() {
            let left = x + CGFloat(index) * column
            NSColor.separatorColor.setFill()
            if index > 0 { NSRect(x: left, y: 0, width: 1, height: head).fill() }
            NSColor.labelColor.withAlphaComponent(0.22).setFill()
            NSBezierPath.smooth(NSRect(x: left + 14, y: head + 12, width: kind == 0 ? 40 : 30, height: 6), radius: 3)
                .fill()
            for (row, length) in lengths.enumerated() {
                let y = head - 22 - CGFloat(row) * 20
                NSColor.labelColor.withAlphaComponent(0.12).setFill()
                NSBezierPath.smooth(NSRect(x: left + 14, y: y, width: 10, height: 10), radius: 3).fill()
                NSColor.labelColor.withAlphaComponent(0.2).setFill()
                NSBezierPath.smooth(NSRect(x: left + 30, y: y + 2, width: CGFloat(length), height: 6), radius: 3)
                    .fill()
            }
        }
    }
}

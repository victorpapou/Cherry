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
        didSet { if on != oldValue { run() } }
    }
    private let sign = SwipeSign()
    private var timer: Timer?
    private var start = Date()
    private var armed = false
    private var shift: CGFloat = 0
    /// Which of the two pretend spaces stands first.
    private var count = 0
    private static let beat = 3.2

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(sign)
        sign.show(SwipeTarget(icon: "house.fill", color: .systemOrange), part: 0, appear: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 120) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        run()
    }

    private func run() {
        timer?.invalidate()
        timer = nil
        shift = 0
        count = 0
        armed = false
        sign.show(SwipeTarget(icon: "house.fill", color: .systemOrange), part: 0, appear: 0)
        needsDisplay = true
        guard on, window != nil else { return }
        start = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func step() {
        guard window?.isVisible == true else { return }
        let t = Date().timeIntervalSince(start).truncatingRemainder(dividingBy: Self.beat)
        func ease(_ x: Double) -> CGFloat { CGFloat(x * x * (3 - 2 * x)) }
        // Wait, pull, hold, let go.
        let part: CGFloat = t < 0.4 ? 0 : t < 1.6 ? ease((t - 0.4) / 1.2) : 1
        let gone: CGFloat = t < 2.2 ? 0 : ease(min((t - 2.2) / 0.3, 1))
        let appear = min(part / 0.3, 1) * (1 - gone)
        // Pulled, the board gives; let go, it leaves and the next comes in.
        let turn: CGFloat = t < 2.2 ? 0 : ease(min((t - 2.2) / 0.55, 1))
        shift = t < 2.2 ? -28 * part : -28 - (bounds.width - 28) * turn
        if t < 0.4 { count = Int(Date().timeIntervalSince(start) / Self.beat) }
        let size = SwipeSign.size
        sign.frame = NSRect(
            x: bounds.maxX - size - 8 - 8 * min(part / 0.3, 1), y: bounds.midY - size / 2, width: size, height: size
        )
        sign.show(SwipeTarget(icon: "house.fill", color: .systemOrange), part: part, appear: appear)
        if (part >= 1) != armed {
            armed = part >= 1
            if armed { sign.pop() }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        board(count % 2, at: shift)
        // The next space follows the one leaving, from the right.
        board((count + 1) % 2, at: shift + bounds.width)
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

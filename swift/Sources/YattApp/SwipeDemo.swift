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
    private static let beat = 3.2

    override init(frame: NSRect) {
        super.init(frame: frame)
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
        shift = -28 * part * (1 - gone)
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
        NSColor.labelColor.withAlphaComponent(0.05).setStroke()
        let grid = NSBezierPath()
        for x in stride(from: bounds.minX, through: bounds.maxX, by: 16) {
            grid.move(to: NSPoint(x: x, y: 0))
            grid.line(to: NSPoint(x: x, y: bounds.maxY))
        }
        for y in stride(from: bounds.minY, through: bounds.maxY, by: 16) {
            grid.move(to: NSPoint(x: 0, y: y))
            grid.line(to: NSPoint(x: bounds.maxX, y: y))
        }
        grid.stroke()
        // Three little columns with their tasks.
        let column = NSSize(width: 74, height: 76)
        let left = bounds.midX - column.width * 1.5 - 8 + shift
        for index in 0..<3 {
            let frame = NSRect(
                x: left + CGFloat(index) * (column.width + 8), y: bounds.midY - column.height / 2,
                width: column.width, height: column.height
            )
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath.smooth(frame, radius: 8).fill()
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            for line in 0..<(3 - index % 2) {
                let y = frame.maxY - 16 - CGFloat(line) * 16
                NSBezierPath.smooth(NSRect(x: frame.minX + 8, y: y, width: 8, height: 8), radius: 2).fill()
                NSBezierPath.smooth(
                    NSRect(x: frame.minX + 22, y: y + 1, width: CGFloat(40 - line * 7), height: 6), radius: 3
                ).fill()
            }
        }
    }
}

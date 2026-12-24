import AppKit

/// An overlay scroller flashes by itself when its view changes size: here it
/// comes only with a scroll (owner 2026-12-24). Where the system always shows
/// scrollers, they stay as they are.
class QuietScrollView: NSScrollView {
    private var watch: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A drag of the knob or a swipe of the pad.
        watch = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: self, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.hush(false) } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { hush(true) }
        super.setFrameSize(size)
    }

    /// A wheel's notches make no live scroll.
    override func scrollWheel(with event: NSEvent) {
        hush(false)
        super.scrollWheel(with: event)
    }

    private func hush(_ quiet: Bool) {
        let alpha: CGFloat = quiet && scrollerStyle == .overlay ? 0 : 1
        verticalScroller?.alphaValue = alpha
        horizontalScroller?.alphaValue = alpha
    }
}

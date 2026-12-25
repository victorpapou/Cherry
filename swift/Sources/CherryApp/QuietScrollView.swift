import AppKit

/// An overlay scroller flashes by itself when the system lays its view out
/// anew, a window's resize included, even where the view keeps its size. So it
/// is unseen except while the user scrolls (owner 2026-12-24). Where the system
/// always shows scrollers, they stay as they are.
class QuietScrollView: NSScrollView {
    /// How long after the last scroll it stays: the system's own fade is over
    /// by then, and a flash of its own has nothing to show.
    static let linger: TimeInterval = 1.5

    private var watch: [NSObjectProtocol] = []
    private var scrolling = false
    private var rest: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A drag of the knob or a swipe of the pad, its glide included.
        for (name, held) in [
            (NSScrollView.willStartLiveScrollNotification, true),
            (NSScrollView.didEndLiveScrollNotification, false),
        ] {
            watch.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.rouse(held: held) }
            })
        }
        // A resize soon after a scroll must not find the scroller still seen.
        watch.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) {
            [weak self] note in
            let resized = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, resized == self.window.map(ObjectIdentifier.init) else { return }
                self.hush()
            }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// A new scroller comes with a new tile.
    override func tile() {
        super.tile()
        dress()
    }

    /// A wheel's notches make no live scroll.
    override func scrollWheel(with event: NSEvent) {
        rouse(held: false)
        super.scrollWheel(with: event)
    }

    /// Seen from now; `held` while a live scroll runs, else for `linger`.
    private func rouse(held: Bool) {
        rest?.cancel()
        rest = nil
        scrolling = true
        dress()
        guard !held else { return }
        let work = DispatchWorkItem { [weak self] in self?.hush() }
        rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger, execute: work)
    }

    private func hush() {
        rest?.cancel()
        rest = nil
        scrolling = false
        dress()
    }

    private func dress() {
        let alpha: CGFloat = !scrolling && scrollerStyle == .overlay ? 0 : 1
        verticalScroller?.alphaValue = alpha
        horizontalScroller?.alphaValue = alpha
    }
}

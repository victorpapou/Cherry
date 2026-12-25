import AppKit
import CherryUI

/// The capsule ⌘P turns into over a found note: each word of the query is lit
/// in the note, ↵ and ⇧↵ walk the places, esc and the cross turn it back into
/// the palette. It is one more button of the window's bottom row: the system's
/// glass, the buttons' height and line, the middle of the window while that is
/// free, and toasts rise over it (owner 2026-12-23).
/// DESIGN-TODO: there is no mock of the capsule in Sketch.
@MainActor
final class NoteFind: NSView, NSTextFieldDelegate {
    static let height = TimerBar.height
    static let width: CGFloat = 360

    let field = NSTextField()
    private let count = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var buttons: [BareButton] = []
    /// The footer island's own surface.
    private let surface: NSView
    private let root = NSView()
    /// Follows what comes and goes in the row, as the toasts do.
    private var watch: Timer?
    private var morphing = false
    private weak var text: PageBodyTextView?
    private(set) var hits: [NSRange] = []
    private(set) var at = 0
    /// Esc or the cross, with the words in the field.
    var onClose: ((String) -> Void)?

    /// Every place any of the words stands, in reading order, overlaps joined.
    nonisolated static func hits(in text: String, query: String) -> [NSRange] {
        let text = text as NSString
        var found: [NSRange] = []
        for word in query.split(whereSeparator: \.isWhitespace).map(String.init) {
            var from = 0
            while from < text.length {
                let hit = text.range(
                    of: word, options: [.caseInsensitive, .diacriticInsensitive],
                    range: NSRange(location: from, length: text.length - from)
                )
                guard hit.location != NSNotFound, hit.length > 0 else { break }
                found.append(hit)
                from = NSMaxRange(hit)
            }
        }
        return found.sorted { $0.location < $1.location }.reduce(into: []) { all, next in
            if let last = all.last, next.location < NSMaxRange(last) {
                all[all.count - 1] = NSUnionRange(last, next)
            } else {
                all.append(next)
            }
        }
    }

    init(text: PageBodyTextView, query: String) {
        self.text = text
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            ButtonGlass.dress(glass, interactive: false)
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .withinWindow
            effect.wantsLayer = true
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            surface = effect
        }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        addSubview(surface)
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.contentView = root
        } else {
            surface.addSubview(root)
        }
        round(Self.height / 2)

        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        root.addSubview(icon)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.stringValue = query
        field.delegate = self
        (field.cell as? NSTextFieldCell)?.isScrollable = true
        root.addSubview(field)
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        root.addSubview(count)
        buttons = [
            ("chevron.up", #selector(previous)), ("chevron.down", #selector(next(_:))),
            ("xmark", #selector(shut)),
        ].map { symbol, action in
            // The bare signs' own button, with the same ink under the pointer.
            let button = BareButton(symbol: symbol, hoverPadding: 0, pointSize: 13)
            button.press = { [weak self] in _ = self?.perform(action, with: nil) }
            root.addSubview(button)
            return button
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(edited), name: NSText.didChangeNotification, object: text
        )
        search()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        surface.frame = bounds
        root.frame = bounds
        let mid = bounds.height / 2
        icon.frame = NSRect(x: 14, y: mid - 8, width: 16, height: 16)
        var right = bounds.width - 8
        for button in buttons.reversed() {
            right -= 26
            button.frame = NSRect(x: right, y: mid - 13, width: 26, height: 26)
        }
        count.frame = NSRect(x: right - 52, y: mid - 7, width: 48, height: 14)
        field.frame = NSRect(x: 36, y: mid - 8.5, width: max(0, right - 56 - 36), height: 17)
    }

    private func round(_ radius: CGFloat) {
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            surface.layer?.cornerRadius = radius
        }
    }

    /// Where the capsule stands along the row: `width` wide about `centre`
    /// inside `room`, moved aside (and narrowed only when nothing is as wide)
    /// so that it lies on none of the `taken` spans.
    nonisolated static func span(
        width: CGFloat, centre: CGFloat, room: ClosedRange<CGFloat>,
        taken: [ClosedRange<CGFloat>], gap: CGFloat
    ) -> (x: CGFloat, width: CGFloat) {
        var free: [ClosedRange<CGFloat>] = []
        var from = room.lowerBound
        for hold in taken.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if hold.lowerBound - gap > from { free.append(from ... min(hold.lowerBound - gap, room.upperBound)) }
            from = max(from, hold.upperBound + gap)
        }
        if from < room.upperBound { free.append(from ... room.upperBound) }
        func place(_ hole: ClosedRange<CGFloat>) -> (x: CGFloat, width: CGFloat) {
            let wide = min(width, hole.upperBound - hole.lowerBound)
            return (min(max(centre - wide / 2, hole.lowerBound), hole.upperBound - wide), wide)
        }
        // The widest place there is, and of those the one nearest the centre.
        func off(_ at: (x: CGFloat, width: CGFloat)) -> CGFloat { abs(at.x + at.width / 2 - centre) }
        return free.map(place).min { $0.width != $1.width ? $0.width > $1.width : off($0) < off($1) }
            ?? (centre - width / 2, width)
    }

    /// In the bottom row of `host`, a window's frame view: on the buttons'
    /// line, right of the sidebar, clear of the other buttons.
    private func rest(in host: NSView) -> NSRect {
        let inset = (Layout.columnFooterHeight - TimerBar.height) / 2
        let y = host.isFlipped ? host.bounds.height - inset - Self.height : inset
        var taken: [ClosedRange<CGFloat>] = []
        for view in FooterSlot.views.allObjects where view !== self && view.window === host.window
            && !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 && view.bounds.width > 0 {
            let rect = host.convert(view.bounds, from: view)
            let low = host.isFlipped ? host.bounds.height - rect.maxY : rect.minY
            if low < Layout.columnFooterHeight, low > -Self.height { taken.append(rect.minX ... rect.maxX) }
        }
        func footer(_ view: NSView) -> WindowFooter? {
            view as? WindowFooter ?? view.subviews.lazy.compactMap(footer).first
        }
        // The window's footer starts where the sidebar ends.
        let left = (footer(host).map { host.convert($0.bounds, from: $0).minX } ?? 0) + inset
        let place = Self.span(
            width: Self.width, centre: host.bounds.midX,
            room: left ... max(left, host.bounds.width - inset), taken: taken, gap: 8
        )
        return NSRect(x: place.x.rounded(), y: y, width: place.width.rounded(), height: Self.height)
    }

    /// Stands in `host` and, from the palette's plate at `screen`, shrinks
    /// into place.
    func stand(in host: NSView, from screen: NSRect?) {
        host.addSubview(self)
        let rest = rest(in: host)
        frame = rest
        guard let screen, let window = host.window else { return settled() }
        morph(from: host.convert(window.convertFromScreen(screen), from: nil), to: rest, arriving: true) {
            [weak self] in self?.settled()
        }
    }

    /// Now one of the row's buttons.
    private func settled() {
        morphing = false
        FooterSlot.views.add(self)
    }

    private func follow() {
        guard let host = superview, !morphing, !Glide.isMoving(self) else { return }
        let rest = rest(in: host)
        guard abs(rest.minX - frame.minX) > 0.5 || abs(rest.width - frame.width) > 0.5
            || abs(rest.minY - frame.minY) > 0.5 else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            frame = rest
        } else {
            Glide.frame(self, to: rest, spring: Motion.fast.eased)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch?.invalidate()
        watch = window == nil ? nil : Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    /// Grows into the palette's plate at `screen`, its own words melting.
    func leave(to screen: NSRect, done: @escaping () -> Void) {
        guard let host = superview, let window else { return done() }
        // No longer the row's: a toast comes back down as the plate grows.
        FooterSlot.views.remove(self)
        morph(from: frame, to: host.convert(window.convertFromScreen(screen), from: nil), arriving: false, done: done)
    }

    private func morph(from: NSRect, to: NSRect, arriving: Bool, done: (() -> Void)? = nil) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            done?()
            return
        }
        morphing = true
        let small = Self.height / 2, big = CommandPalette.radius
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        let step = { [weak self] (t: CGFloat) in
            guard let self else { return }
            frame = NSRect(
                x: mix(from.minX, to.minX, t), y: mix(from.minY, to.minY, t),
                width: mix(from.width, to.width, t), height: mix(from.height, to.height, t)
            )
            round(arriving ? mix(big, small, t) : mix(small, big, t))
            for view in root.subviews {
                view.alphaValue = min(max(arriving ? t : 1 - t * 2, 0), 1)
            }
            layoutSubtreeIfNeeded()
        }
        step(0)
        Glide.value(self, "morph", from: 0, to: 1, law: Motion.normal.eased, apply: step, done: done)
    }

    /// Lights the words anew and goes to the first place.
    private func search() {
        at = 0
        collect()
        reveal()
    }

    private func collect() {
        hits = text.map { Self.hits(in: $0.string, query: field.stringValue) } ?? []
        at = min(at, max(0, hits.count - 1))
        count.stringValue = hits.isEmpty ? "0" : "\(at + 1)/\(hits.count)"
        text?.find = hits.isEmpty ? nil : (field.stringValue, at)
    }

    /// Scrolls the note to the place the count names.
    func reveal() {
        guard let text, hits.indices.contains(at) else { return }
        let rect = SoftSelection.rects(text, hits[at]).first
        if let rect { text.scrollToVisible(rect.insetBy(dx: 0, dy: -80)) }
    }

    func step(_ delta: Int) {
        guard !hits.isEmpty else { return }
        at = (at + delta + hits.count) % hits.count
        collect()
        reveal()
    }

    @objc private func previous() { step(-1) }
    @objc private func next(_ sender: Any?) { step(1) }
    @objc func shut() {
        text?.find = nil
        onClose?(field.stringValue)
    }

    @objc private func edited() { collect() }

    func controlTextDidChange(_ obj: Notification) { search() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            step(shift ? -1 : 1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.cancelOperation(_:)): shut()
        default: return false
        }
        return true
    }
}

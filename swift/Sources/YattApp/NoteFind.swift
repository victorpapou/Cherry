import AppKit
import YattUI

/// The capsule ⌘P turns into over a found note: each word of the query is lit
/// in the note, ↵ and ⇧↵ walk the places, esc and the cross turn it back into
/// the palette. It stands at the middle of the window's foot.
/// DESIGN-TODO: there is no mock of the capsule in Sketch.
@MainActor
final class NoteFind: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 40
    static let width: CGFloat = 360

    let field = NSTextField()
    private let count = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var buttons: [NSButton] = []
    private let under = PaletteShadow(frame: .zero)
    private let material = PaletteMaterial(frame: .zero)
    private let root = NSView()
    private let plate = PalettePlate(frame: .zero)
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
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        under.scale = 0.4
        addSubview(under)
        material.contentView = root
        // In the note's own window: the text under the capsule is what blurs.
        material.blendingMode = .withinWindow
        addSubview(material)
        addSubview(plate)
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
            let button = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
                target: self, action: action
            )
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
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
        for view in [under, material, root] as [NSView] { view.frame = bounds }
        plate.frame = bounds.insetBy(dx: -PalettePlate.line, dy: -PalettePlate.line)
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
        under.radius = radius
        material.radius = radius
        plate.radius = radius
    }

    /// The middle of the foot of `host`, a window's frame view.
    static func rest(in host: NSView) -> NSRect {
        let width = min(Self.width, host.bounds.width - 32)
        let y = host.isFlipped ? host.bounds.height - 16 - height : 16
        return NSRect(x: ((host.bounds.width - width) / 2).rounded(), y: y, width: width, height: height)
    }

    /// Stands in `host` and, from the palette's plate at `screen`, shrinks
    /// into place.
    func stand(in host: NSView, from screen: NSRect?) {
        let rest = Self.rest(in: host)
        frame = rest
        autoresizingMask = [.minXMargin, .maxXMargin, host.isFlipped ? .minYMargin : .maxYMargin]
        host.addSubview(self)
        guard let screen, let window = host.window else { return }
        morph(from: host.convert(window.convertFromScreen(screen), from: nil), to: rest, arriving: true)
    }

    /// Grows into the palette's plate at `screen`, its own words melting.
    func leave(to screen: NSRect, done: @escaping () -> Void) {
        guard let host = superview, let window else { return done() }
        morph(from: frame, to: host.convert(window.convertFromScreen(screen), from: nil), arriving: false, done: done)
    }

    private func morph(from: NSRect, to: NSRect, arriving: Bool, done: (() -> Void)? = nil) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            done?()
            return
        }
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

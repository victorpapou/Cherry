import AppKit
import YattUI

/// The capsule ⌘P turns into over a found note: each word of the query is lit
/// in the note, ↵ and ⇧↵ walk the places, esc puts it away.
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
    private let glass = NSGlassEffectView()
    private let root = NSView()
    private let plate = PalettePlate(frame: .zero)
    private weak var text: PageBodyTextView?
    private(set) var hits: [NSRange] = []
    private(set) var at = 0
    var onClose: (() -> Void)?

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
        let radius = Self.height / 2
        under.radius = radius
        addSubview(under)
        glass.cornerRadius = radius
        glass.style = .regular
        glass.tintColor = .windowBackgroundColor.withAlphaComponent(0.6)
        glass.contentView = root
        addSubview(glass)
        plate.radius = radius
        root.addSubview(plate)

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
        for view in [under, glass, root, plate] as [NSView] { view.frame = bounds }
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
        onClose?()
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

import AppKit
import CherryUI

/// The keys held right now, by the sign a plate shows.
@MainActor
enum Keyboard {
    static let changed = Notification.Name("cherry.keys")
    private(set) static var down: Set<String> = []
    private static var monitor: Any?

    private static let named: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "␣", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        // By the key's place, so any layout lights the Latin plate.
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
        12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 31: "O", 32: "U", 34: "I", 35: "P",
        37: "L", 38: "J", 40: "K", 45: "N", 46: "M", 43: ",", 47: ".", 44: "/",
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
    ]

    static func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            let kept = MainActor.assumeIsolated { () -> Bool in
                take(event)
                // ↩ and ⎋ still close the help.
                return event.type == .keyDown && down.isDisjoint(with: ["↩", "⎋"]) && practised.contains(down)
            }
            return kept ? nil : event
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { set([]) }
        }
    }

    static let modifiers: Set<String> = ["⌘", "⌥", "⇧", "⌃", "🌐"]

    /// The combos being practised: a key that completes one is kept from the
    /// app, so trying «⌘D» does not duplicate anything behind the help.
    static var practised: [Set<String>] = []

    private static func take(_ event: NSEvent) {
        var keys = down.subtracting(modifiers)
        switch event.type {
        case .keyDown:
            // AppKit swallows key-ups under ⌘: the new key takes the place
            // of the last.
            if let key = named[event.keyCode] { keys = keys.intersection(modifiers).union([key]) }
        case .keyUp: if let key = named[event.keyCode] { keys.remove(key) }
        // AppKit swallows key-ups under ⌘: a change of modifiers lets all go.
        default: keys = []
        }
        for (flag, sign) in [(NSEvent.ModifierFlags.command, "⌘"), (.option, "⌥"), (.shift, "⇧"),
                             (.control, "⌃"), (.function, "🌐")]
        where event.modifierFlags.contains(flag) {
            // Arrows carry the function flag on their own.
            if flag != .function || event.type == .flagsChanged { keys.insert(sign) }
        }
        set(keys)
    }

    private static func set(_ keys: Set<String>) {
        guard keys != down else { return }
        down = keys
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// A key as on Apple's keyboard — square, the wide ones long (owner
/// 2026-12-23) —
/// flat until held; held, it darkens and sinks in the same
/// place (owner 2026-12-23).
@MainActor
enum Keycap {
    /// One key for the whole app (owner 2026-12-19): in a line of text, in the
    /// empty pane and in the help sheet.
    private static let face: CGFloat = 17
    private static let long: [String: CGFloat] = ["⌘": 23, "⇧": 29, "↩": 29, "⇥": 25, "⌫": 25]
    /// Clear room around the face, so its soft edge never meets the view's.
    private static let pad: CGFloat = 0.5
    static let height = face + 2 * pad
    private static var font: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize) }

    static func width(_ text: String) -> CGFloat {
        let word = ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
        return (long[text] ?? (text.count > 1 ? max(face, word + 10) : face)) + 2 * pad
    }

    /// Draws into an unflipped `rect`.
    static func draw(_ text: String, in rect: NSRect, pressed: Bool, lit: Bool = false) {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let key = rect.insetBy(dx: pad, dy: pad)
        let path = TaskImages.continuous(key, 4.5)
        // Held, both themes do the same: the face darkens, a shade falls
        // under its upper edge and the sign goes down with it.
        let fill: CGFloat = dark ? (pressed ? 0.17 : 0.27) : (pressed ? 0.85 : 1)
        NSColor(white: fill, alpha: 1).setFill()
        if lit { Palette.accent.setFill() }
        path.fill()
        if pressed { hollow(key, alpha: dark ? 0.6 : 0.3) }
        let rim = TaskImages.continuous(key.insetBy(dx: 0.25, dy: 0.25), 4.25)
        NSColor(white: dark ? 1 : 0, alpha: pressed ? 0.16 : 0.12).setStroke()
        rim.lineWidth = 0.5
        rim.stroke()
        let label = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: lit ? NSColor.white : pressed ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2 - (pressed ? 0.5 : 0)))
    }

    /// A shadow inside the face, falling from its upper edge.
    private static func hollow(_ key: NSRect, alpha: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        TaskImages.continuous(key, 4.5).addClip()
        // The hole is a little wider than the clip: the black that casts the
        // shadow must not touch the edge, or it leaves a ragged dark fringe.
        let around = NSBezierPath(rect: key.insetBy(dx: -20, dy: -20))
        around.append(TaskImages.continuous(key.insetBy(dx: -1, dy: -1), 5.5))
        around.windingRule = .evenOdd
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        NSColor.black.setFill()
        around.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A key of the help sheet: down while the real one is held. With a combo, it
/// answers only while what is held fits that combo, and lights up when the
/// whole of it is down.
final class KeycapView: NSView {
    private let text: String
    private let combo: Set<String>?
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var lit = false {
        didSet {
            guard lit != oldValue else { return }
            needsDisplay = true
        }
    }

    init(_ text: String, combo: [String]? = nil) {
        self.text = text
        let signs = combo?.map { $0 == L10n.Common.keySpace ? "␣" : $0 }
        self.combo = signs.map(Set.init)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        Keyboard.watch()
        NotificationCenter.default.addObserver(self, selector: #selector(keys), name: Keyboard.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: Keycap.width(text), height: Keycap.height) }

    @objc private func keys() {
        let down = Keyboard.down
        let sign = text == L10n.Common.keySpace ? "␣" : text
        pressed = down.contains(sign) && (combo.map { down.isSubset(of: $0) } ?? true)
        lit = combo.map { down == $0 } ?? false
    }

    override func draw(_ dirtyRect: NSRect) { Keycap.draw(text, in: bounds, pressed: pressed, lit: lit) }
}


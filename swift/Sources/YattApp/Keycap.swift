import AppKit
import YattUI

/// The keys held right now, by the sign a plate shows.
@MainActor
enum Keyboard {
    static let changed = Notification.Name("yatt.keys")
    /// A key went down anew, the same as before too.
    static let struck = Notification.Name("yatt.strike")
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
                if event.type == .keyDown, !event.isARepeat {
                    NotificationCenter.default.post(name: struck, object: nil)
                }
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

/// A key the size of a space's plate, a little thicker underneath; held, the
/// face goes down into that edge.
@MainActor
enum Keycap {
    private static let face: CGFloat = 17
    private static let travel: CGFloat = 1.5
    static let height = face + travel
    private static var font: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize) }

    static func width(_ text: String) -> CGFloat {
        max(21, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 10)
    }

    /// Draws into an unflipped `rect`.
    static func draw(_ text: String, in rect: NSRect, pressed: Bool, lit: Bool = false) {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // The edge under the face.
        Palette.contentBG.setFill()
        TaskImages.continuous(NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: face), 5).fill()
        let top = NSRect(
            x: rect.minX, y: rect.minY + (pressed ? 0.25 : travel), width: rect.width, height: face
        )
        let path = TaskImages.continuous(top, 5)
        NSColor(white: dark ? (pressed ? 0.22 : 0.27) : (pressed ? 0.92 : 1), alpha: 1).setFill()
        if lit { NSColor.controlAccentColor.setFill() }
        path.fill()
        let rim = TaskImages.continuous(top.insetBy(dx: 0.25, dy: 0.25), 4.75)
        NSColor(white: dark ? 1 : 0, alpha: 0.14).setStroke()
        rim.lineWidth = 0.5
        rim.stroke()
        let label = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: lit ? NSColor.white : pressed ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: top.midX - size.width / 2, y: top.midY - size.height / 2))
    }
}

/// A key of the help sheet: down while the real one is held. With a combo, it
/// answers only while what is held fits that combo, and lights up when the
/// whole of it is down.
final class KeycapView: NSView {
    private let text: String
    private let combo: Set<String>?
    /// The plate the combo counts by: the combo's own key.
    private let throwsConfetti: Bool
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var lit = false {
        didSet {
            guard lit != oldValue else { return }
            needsDisplay = true
        }
    }

    init(_ text: String, combo: [String]? = nil) {
        self.text = text
        let signs = combo?.map { $0 == "Пробел" ? "␣" : $0 }
        self.combo = signs.map(Set.init)
        throwsConfetti = signs?.last == text && !Keyboard.modifiers.contains(text)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        Keyboard.watch()
        NotificationCenter.default.addObserver(self, selector: #selector(keys), name: Keyboard.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(struck), name: Keyboard.struck, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: Keycap.width(text), height: Keycap.height) }

    @objc private func keys() {
        let down = Keyboard.down
        let sign = text == "Пробел" ? "␣" : text
        pressed = down.contains(sign) && (combo.map { down.isSubset(of: $0) } ?? true)
        lit = combo.map { down == $0 } ?? false
    }

    /// Every fresh strike of a whole combo counts.
    @objc private func struck() { if lit, throwsConfetti { Combo.hit(from: self) } }

    override func draw(_ dirtyRect: NSRect) { Keycap.draw(text, in: bounds, pressed: pressed, lit: lit) }
}


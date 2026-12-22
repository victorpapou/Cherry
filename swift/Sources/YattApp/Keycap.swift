import AppKit
import YattUI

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

/// A square key, flat until held; held, it sinks into a hollow in the same
/// place (owner 2026-12-23).
@MainActor
enum Keycap {
    /// One key for the whole app (owner 2026-12-19): in a line of text, in the
    /// empty pane and in the help sheet.
    private static let face: CGFloat = 17
    /// Room under the face for the light lip of a held key.
    private static let lip: CGFloat = 0.5
    static let height = face + lip
    private static var font: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize) }

    static func width(_ text: String) -> CGFloat {
        max(face, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 10)
    }

    /// Draws into an unflipped `rect`.
    static func draw(_ text: String, in rect: NSRect, pressed: Bool, lit: Bool = false) {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let key = NSRect(x: rect.minX, y: rect.minY + lip, width: rect.width, height: face)
        let path = TaskImages.continuous(key, 4.5)
        let fill: CGFloat = dark ? (pressed ? 0.19 : 0.27) : (pressed ? 0.925 : 1)
        NSColor(white: fill, alpha: 1).setFill()
        if lit { Palette.accent.setFill() }
        path.fill()
        if pressed {
            // The hollow: a shadow falling from the upper edge.
            hollow(path, alpha: dark ? 0.3 : 0.28, blur: dark ? 1 : 3, drop: dark ? 0.75 : 1.5)
        }
        let rim = TaskImages.continuous(key.insetBy(dx: 0.25, dy: 0.25), 4.25)
        NSColor(white: dark ? 1 : 0, alpha: dark ? (pressed ? 0.14 : 0.12) : (pressed ? 0.18 : 0.12)).setStroke()
        rim.lineWidth = 0.5
        rim.stroke()
        if pressed, !dark {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: key.minX - 1, y: rect.minY - 1, width: key.width + 2, height: 5)).addClip()
            let light = TaskImages.continuous(key.insetBy(dx: -0.25, dy: -0.25), 4.75)
            light.lineWidth = 0.5
            NSColor.white.setStroke()
            light.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        let label = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: lit ? NSColor.white : pressed ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: key.midX - size.width / 2, y: key.midY - size.height / 2))
    }

    /// A shadow inside `path`, cast by everything around it.
    private static func hollow(_ path: NSBezierPath, alpha: CGFloat, blur: CGFloat, drop: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let around = NSBezierPath(rect: path.bounds.insetBy(dx: -20, dy: -20))
        around.append(path)
        around.windingRule = .evenOdd
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = NSSize(width: 0, height: -drop)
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


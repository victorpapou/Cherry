import AppKit

/// The keys held right now, by the sign a plate shows.
@MainActor
enum Keyboard {
    static let changed = Notification.Name("yatt.keys")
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
            MainActor.assumeIsolated { take(event) }
            return event
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { set([]) }
        }
    }

    private static func take(_ event: NSEvent) {
        var keys = down.subtracting(["⌘", "⌥", "⇧", "⌃", "🌐"])
        switch event.type {
        case .keyDown: if let key = named[event.keyCode] { keys.insert(key) }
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

/// A key with a body under its face; held, the face goes down into it.
enum Keycap {
    static let height: CGFloat = 19
    private static let travel: CGFloat = 2.5
    private static var font: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium) }

    static func width(_ text: String) -> CGFloat {
        max(20, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 10)
    }

    /// Draws into an unflipped `rect`.
    static func draw(_ text: String, in rect: NSRect, pressed: Bool) {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let body = NSRect(x: rect.minX + 0.5, y: rect.minY + 0.5, width: rect.width - 1, height: rect.height - 1)
        // The side of the key.
        NSColor(white: dark ? 0.05 : 0.68, alpha: 1).setFill()
        NSBezierPath.smooth(NSRect(x: body.minX, y: body.minY, width: body.width, height: body.height - travel), radius: 5).fill()
        let lift = pressed ? 0.5 : travel
        let face = NSRect(x: body.minX, y: body.minY + lift, width: body.width, height: body.height - travel)
        let path = NSBezierPath.smooth(face, radius: 5)
        NSGradient(
            starting: NSColor(white: dark ? (pressed ? 0.24 : 0.30) : (pressed ? 0.90 : 0.96), alpha: 1),
            ending: NSColor(white: dark ? (pressed ? 0.28 : 0.38) : (pressed ? 0.93 : 1), alpha: 1)
        )?.draw(in: path, angle: 90)
        NSColor(white: dark ? 1 : 0, alpha: dark ? 0.14 : 0.14).setStroke()
        path.lineWidth = 0.5
        path.stroke()
        let label = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: pressed ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
    }
}

/// A key of the help sheet: down while the real one is held.
final class KeycapView: NSView {
    private let text: String
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }

    init(_ text: String) {
        self.text = text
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

    @objc private func keys() { pressed = Keyboard.down.contains(text) }

    override func draw(_ dirtyRect: NSRect) { Keycap.draw(text, in: bounds, pressed: pressed) }
}

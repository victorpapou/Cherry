import AppKit
import YattUI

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
    /// The plate the confetti flies from: the combo's own key.
    private let throwsConfetti: Bool
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var lit = false {
        didSet {
            guard lit != oldValue else { return }
            needsDisplay = true
            if lit, throwsConfetti { Confetti.burst(from: self) }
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

    override func draw(_ dirtyRect: NSRect) { Keycap.draw(text, in: bounds, pressed: pressed, lit: lit) }
}

/// A short burst of paper from a key.
@MainActor
enum Confetti {
    private static let paper: CGImage? = {
        let context = CGContext(
            data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(CGColor(gray: 1, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        return context?.makeImage()
    }()

    static func burst(from view: NSView) {
        guard !view.visibleRect.isEmpty, let ground = view.window?.contentView, let layer = ground.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let emitter = CAEmitterLayer()
        let spot = ground.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)
        emitter.emitterPosition = spot
        let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .systemPink]
        emitter.emitterCells = colors.map { color in
            let cell = CAEmitterCell()
            cell.contents = paper
            cell.color = color.cgColor
            cell.birthRate = 110
            cell.lifetime = 1.1
            cell.lifetimeRange = 0.3
            cell.velocity = 150
            cell.velocityRange = 70
            // Up and to the sides, then it falls.
            cell.emissionLongitude = ground.isFlipped ? -.pi / 2 : .pi / 2
            cell.emissionRange = .pi / 2.5
            cell.yAcceleration = ground.isFlipped ? 420 : -420
            cell.spin = 4
            cell.spinRange = 8
            cell.scale = 0.45
            cell.scaleRange = 0.2
            cell.alphaSpeed = -0.8
            return cell
        }
        emitter.beginTime = CACurrentMediaTime()
        emitter.zPosition = 100
        layer.addSublayer(emitter)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { emitter.birthRate = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { emitter.removeFromSuperlayer() }
    }
}

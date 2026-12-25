import AppKit
import ApplicationServices
import UniformTypeIdentifiers
import UserNotifications
import YattFFIBindings
import CherryUI

/// How a forbidden page or app gets shut. Swapped whole if the way changes
/// (a network filter, another platform); the rules stay in the core.
@MainActor
protocol BlockEnforcer {
    /// One look at what is in front. True if something was shut.
    func enforce(apps: [String], siteBlocked: (String) -> Bool) -> Bool
}

/// Blocking while a pomodoro's work phase runs (owner 2026-12-13). It lives
/// only inside the running app and changes nothing in the system.
@MainActor
final class Blocker: ObservableObject {
    static private(set) var current: Blocker?
    /// The product words (owner 2026-12-18): the joke text is gone.
    static var words: String { L10n.Blocker.message }

    @Published private(set) var rules: BlockRules
    private(set) var active = false
    private let core: Core
    private let enforcer: BlockEnforcer
    private var working = false
    private var timer: Timer?
    private let notice = BlockNotice()
    /// Switching it off in the middle of work throws the run away.
    var onGiveUp: () -> Void = {}

    init(core: Core, enforcer: BlockEnforcer = AccessibilityEnforcer()) {
        self.core = core
        self.enforcer = enforcer
        rules = core.blockRules()
        Self.current = self
    }

    func follow(_ state: TimerState) {
        working = state.mode == .pomodoro && state.phase == .work && state.isRunning
        arm()
    }

    func change(_ edit: (inout BlockRules) -> Void) {
        var next = rules
        edit(&next)
        guard next != rules else { return }
        let gaveUp = active && !next.enabled
        do { try core.setBlockRules(rules: next) } catch { return NSSound.beep() }
        rules = next
        if next.enabled { AccessibilityEnforcer.ask() }
        arm()
        if gaveUp { onGiveUp() }
    }

    private func arm() {
        let on = working && rules.enabled
        guard on != active else { return }
        active = on
        timer?.invalidate()
        timer = nil
        guard on else { return notice.hide() }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        if enforcer.enforce(apps: rules.apps, siteBlocked: { core.siteBlocked(address: $0) }) {
            notice.show(Self.words)
        }
    }
}

/// macOS by «Универсальный доступ»: the listed app is hidden, a listed page's
/// tab is closed with ⌘W.
@MainActor
final class AccessibilityEnforcer: BlockEnforcer {
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
        "com.google.Chrome.canary", "org.chromium.Chromium", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.microsoft.edgemac", "com.brave.Browser",
        "ru.yandex.desktop.yandex-browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
        "org.mozilla.firefox", "app.zen-browser.zen",
    ]
    /// A closing tab is still in front for a moment: no second ⌘W into it.
    private var quietUntil = Date.distantPast

    static var trusted: Bool { AXIsProcessTrusted() }

    static func ask() {
        // The key's own name: the constant is not safe to share across actors.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Asks, and opens the system's own page for it.
    static func open() {
        ask()
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }

    func enforce(apps: [String], siteBlocked: (String) -> Bool) -> Bool {
        guard Date() > quietUntil, let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return false }
        if apps.contains(id) {
            app.hide()
            quietUntil = Date().addingTimeInterval(1)
            return true
        }
        guard Self.browsers.contains(id), Self.trusted,
              let address = address(of: app.processIdentifier), siteBlocked(address) else { return false }
        closeTab(app.processIdentifier)
        quietUntil = Date().addingTimeInterval(1.5)
        return true
    }

    /// The address of the page in the focused window: its web area's.
    private func address(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        // Chromium builds its tree only for those who say they read it.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = value(app, kAXFocusedWindowAttribute) else { return nil }
        var queue = [window as! AXUIElement], seen = 0
        while seen < queue.count, seen < 600 {
            let element = queue[seen]
            seen += 1
            if value(element, kAXRoleAttribute) as? String == "AXWebArea" {
                return (value(element, "AXURL") as? URL)?.absoluteString
            }
            queue += value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
    }

    private func closeTab(_ pid: pid_t) {
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: down)
            key?.flags = .maskCommand
            key?.postToPid(pid)
        }
    }
}

/// The word over everything, and the same as a notification.
@MainActor
final class BlockNotice {
    private var panel: NSPanel?
    private var hiding: Timer?

    func show(_ text: String) {
        hide()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 28)
        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        back.material = .hudWindow
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 14
        back.layer?.cornerCurve = .continuous
        label.setFrameOrigin(NSPoint(x: 20, y: 14))
        back.addSubview(label)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = back
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 24))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        hiding = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        // Tests run without a bundle, where the centre cannot be asked.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let content = UNMutableNotificationContent()
        content.title = "Cherry"
        content.body = text
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "cherry.blocked", content: content, trigger: nil)
        )
    }

    func hide() {
        hiding?.invalidate()
        panel?.close()
        panel = nil
    }
}

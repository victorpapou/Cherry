import AppKit
import UserNotifications
import CherryUI

/// The permissions of the first launch, a window of their own as in Rex
/// (owner 2026-12-19). `fake` asks nothing of the system.
@MainActor
final class PermissionsWindow: NSObject, NSWindowDelegate {
    enum Kind: String, CaseIterable {
        case icloud, notifications, accessibility

        var symbol: String {
            switch self {
            case .icloud: "icloud"
            case .notifications: "bell.badge"
            case .accessibility: "hand.raised"
            }
        }
    }

    let window: NSWindow
    var onContinue: (() -> Void)?
    private let fake: Bool
    private let report: (String, String) -> Void
    private var buttons: [Kind: NSButton] = [:]
    private let hint = NSTextField(wrappingLabelWithString: " ")
    private var poll: Timer?

    init(fake: Bool, report: @escaping (String, String) -> Void) {
        self.fake = fake
        self.report = report
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 460),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        super.init()
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = L10n.text("onb-perm-title")
        window.delegate = self

        let title = NSTextField(labelWithString: L10n.text("onb-perm-title"))
        title.font = .boldSystemFont(ofSize: 22)
        let subtitle = NSTextField(labelWithString: L10n.text("onb-perm-subtitle"))
        subtitle.textColor = .secondaryLabelColor

        var views: [NSView] = [title, subtitle]
        for kind in Kind.allCases { views.append(row(kind)) }
        hint.alignment = .center
        hint.textColor = .controlAccentColor
        hint.preferredMaxLayoutWidth = 440
        let go = NSButton(title: L10n.text("onb-continue"), target: self, action: #selector(proceed))
        go.controlSize = .large
        go.keyEquivalent = "\r"
        views += [hint, go]

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(6, after: title)
        stack.setCustomSpacing(22, after: subtitle)
        stack.edgeInsets = NSEdgeInsets(top: 44, left: 32, bottom: 24, right: 32)
        window.contentView = stack
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func row(_ kind: Kind) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        let name = NSTextField(labelWithString: L10n.text("onb-perm-\(kind.rawValue)"))
        name.font = .boldSystemFont(ofSize: 13)
        let why = NSTextField(labelWithString: L10n.text("onb-perm-\(kind.rawValue)-why"))
        why.font = .systemFont(ofSize: 12)
        why.textColor = .secondaryLabelColor
        let words = NSStackView(views: [name, why])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        let button = NSButton(title: L10n.text("onb-perm-allow"), target: self, action: #selector(ask(_:)))
        button.tag = Kind.allCases.firstIndex(of: kind) ?? 0
        buttons[kind] = button
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, words, spacer, button])
        row.spacing = 12
        row.widthAnchor.constraint(equalToConstant: 440).isActive = true
        return row
    }

    @objc private func ask(_ sender: NSButton) {
        let kind = Kind.allCases[sender.tag]
        report(kind.rawValue, "asked")
        hint.stringValue = L10n.text("onb-perm-\(kind.rawValue)-hint")
        if fake {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated { self?.granted(kind) }
            }
            return
        }
        switch kind {
        case .icloud:
            // Reading the folder is what makes macOS ask.
            let drive = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
            if (try? FileManager.default.contentsOfDirectory(atPath: drive.path)) != nil {
                granted(kind)
            } else {
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
            }
        case .notifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] ok, _ in
                Task { @MainActor in
                    if ok {
                        self?.granted(.notifications)
                    } else {
                        // Refused before: only the settings can turn it on.
                        self?.open("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.viktor.cherry")
                    }
                }
            }
        case .accessibility:
            AccessibilityEnforcer.ask()
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            poll?.invalidate()
            poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    if AccessibilityEnforcer.trusted { self?.granted(.accessibility) }
                }
            }
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func granted(_ kind: Kind) {
        guard let button = buttons[kind], button.isEnabled else { return }
        if kind == .accessibility { poll?.invalidate() }
        button.title = L10n.text("onb-perm-granted")
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.isEnabled = false
        hint.stringValue = " "
        report(kind.rawValue, "granted")
    }

    @objc private func proceed() {
        poll?.invalidate()
        onContinue?()
    }

    // The close button is «later».
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        proceed()
        return false
    }
}

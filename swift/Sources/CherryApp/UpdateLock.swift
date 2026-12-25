import AppKit
import SwiftUI
import CherryUI

/// A release may name the oldest build still allowed to write (owner
/// 2026-12-19). Below it the app is read-only: look, select, copy — no
/// changes. The number comes from the appcast (`yattMinimumBuild` of the
/// newest item) and is kept, so going offline does not lift it.
@MainActor
enum UpdateLock {
    static let minimumKey = "update.minimumBuild"

    /// Read by every gate: the store, the text views.
    private(set) static var locked = false
    /// The last moment edits are accepted: unsaved text, the running timer.
    static var willLock: () -> Void = {}
    static var didChange: () -> Void = {}
    /// The window the plate lies over, and the way to the update panel.
    static var hostWindow: () -> NSWindow? = { nil }
    static var update: () -> Void = {}

    /// Our plate is up: the only one an unlock may take down.
    private static var plateShown = false

    private static func closePlate() {
        guard plateShown else { return }
        plateShown = false
        PanelSheet.close()
    }

    /// A dev build is never locked: updating it would drop the owner's patches.
    static func shouldLock(build: Int, minimum: Int, isDev: Bool) -> Bool {
        !isDev && build < minimum
    }

    /// What the feed asks for. A minimum no published build satisfies is a
    /// mistake of the release, and would leave no way out.
    static func minimum(declared: Int, newest: Int) -> Int {
        declared <= newest ? declared : 0
    }

    static func feedLoaded(declared: Int, newest: Int) {
        UserDefaults.standard.set(minimum(declared: declared, newest: newest), forKey: minimumKey)
        refresh()
    }

    static func refresh(
        build: Int = Int(AppVersion.build) ?? 0,
        minimum: Int = UserDefaults.standard.integer(forKey: minimumKey),
        isDev: Bool = AppVersion.isDevBuild
    ) {
        let next = shouldLock(build: build, minimum: minimum, isDev: isDev)
        guard next != locked else { return }
        if next { willLock() }
        locked = next
        didChange()
        // The badge changes its colour and sign.
        NotificationCenter.default.post(name: UpdateStatus.changed, object: nil)
        if next { showPlate() } else { closePlate() }
    }

    /// An edit was tried: say why nothing happened. Always false while
    /// locked, for `shouldChangeText` to return.
    static func allowsEdit() -> Bool {
        if locked { showPlate() }
        return !locked
    }

    static func showPlate() {
        // Next turn: the caller may be in the middle of a key press.
        DispatchQueue.main.async {
            guard locked, let host = hostWindow() else { return }
            let view = NSHostingView(rootView: LockForm(
                look: { closePlate() },
                update: {
                    closePlate()
                    update()
                }
            ))
            guard PanelSheet.isFree else { return }
            plateShown = true
            PanelSheet.present(view, over: host) { closePlate() }
        }
    }
}

/// What a change answers with while the app is read-only.
struct UpdateRequired: LocalizedError {
    var errorDescription: String? { L10n.Update.requiredDetail }
}

/// The update panel's form, for the read-only state.
private struct LockForm: View {
    let look: () -> Void
    let update: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            UpdateDiscView()
                .frame(width: UpdateDisc.side, height: UpdateDisc.side)
                .frame(width: 60, height: 60)
            Text(L10n.Update.requiredTitle)
                .font(.system(size: 15, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(L10n.Update.requiredDetail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(action: look) { Text(L10n.Update.lookOnly).lineLimit(1) }
                    .buttonStyle(SheetCapsule(ink: .primary))
                    .keyboardShortcut(.cancelAction)
                Button(action: update) { Text(L10n.Update.updateNow).lineLimit(1) }
                    .buttonStyle(SheetCapsule(ink: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 280)
        .tint(Color(nsColor: Palette.accent))
    }
}

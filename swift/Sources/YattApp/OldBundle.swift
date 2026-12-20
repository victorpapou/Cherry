import Foundation

/// The app file used to be `Yatt.app`. Sparkle installs an update over the
/// file it found, so a Mac updated from Yatt has Cherry inside `Yatt.app`:
/// the app renames itself and starts again. A real old Yatt left next to a
/// freshly installed Cherry goes to the Trash (owner 2026-12-20).
enum OldBundle {
    /// The new path, when the bundle was moved there.
    static func rename(_ bundle: URL, identifier: String?) -> URL? {
        guard identifier?.hasPrefix("com.viktor.cherry") == true,
              bundle.lastPathComponent == "Yatt.app" else { return nil }
        let new = bundle.deletingLastPathComponent().appendingPathComponent("Cherry.app")
        do {
            // Fails, and changes nothing, when a Cherry is already there.
            try FileManager.default.moveItem(at: bundle, to: new)
        } catch {
            return nil
        }
        return new
    }

    static func trashLeftover(next bundle: URL) {
        guard bundle.lastPathComponent == "Cherry.app" else { return }
        let old = bundle.deletingLastPathComponent().appendingPathComponent("Yatt.app")
        let info = NSDictionary(contentsOf: old.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == OldPreferences.oldDomain else { return }
        try? FileManager.default.trashItem(at: old, resultingItemURL: nil)
    }

    /// True when this process has to quit: the renamed app is starting.
    static func relaunchUnderNewName() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard let new = rename(bundle, identifier: Bundle.main.bundleIdentifier) else {
            trashLeftover(next: bundle)
            return false
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var arguments = ["-n"]
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
            arguments += ["--env", "CFFIXED_USER_HOME=\(home)"]
        }
        open.arguments = arguments + [new.path]
        try? open.run()
        return true
    }
}

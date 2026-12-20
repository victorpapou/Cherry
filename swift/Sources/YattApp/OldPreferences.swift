import Foundation

/// The app's bundle id used to be `com.viktor.yatt` and its keys `yatt.*`.
/// The first launch under the new id copies the old preferences over, so
/// nobody starts from scratch, then removes what the old id left behind
/// (owner 2026-12-20). Runs before anything reads them.
enum OldPreferences {
    static let oldDomain = "com.viktor.yatt"
    static let doneKey = "cherry.adoptedOldPreferences"

    static func adopt(into defaults: UserDefaults = .standard) {
        guard Bundle.main.bundleIdentifier == "com.viktor.cherry",
              let old = defaults.persistentDomain(forName: oldDomain) else { return }
        adopt(old, into: defaults)
        guard defaults.synchronize() else { return }
        defaults.removePersistentDomain(forName: oldDomain)
        removeCaches()
    }

    /// Caches and web storage only: all of it is fetched again when needed.
    private static func removeCaches() {
        let files = FileManager.default
        let library = files.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        for path in ["Caches", "HTTPStorages", "WebKit"].map({ "\($0)/\(oldDomain)" })
            + ["HTTPStorages/\(oldDomain).binarycookies"] {
            try? files.removeItem(at: library.appendingPathComponent(path))
        }
    }

    static func adopt(_ old: [String: Any], into defaults: UserDefaults) {
        guard !defaults.bool(forKey: doneKey) else { return }
        for (key, value) in old {
            defaults.set(value, forKey: key.replacingOccurrences(of: "yatt.", with: "cherry."))
        }
        defaults.set(true, forKey: doneKey)
    }
}

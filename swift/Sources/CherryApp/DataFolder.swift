import Foundation

/// Where the app keeps its data: `~/Library/Application Support/Cherry`.
/// The folder used to be called `Yatt`; the first launch after the rename
/// moves it (one atomic rename, nothing is copied or deleted).
enum DataFolder {
    static let name = "Cherry"
    static let oldName = "Yatt"

    static let url: URL = resolve(in: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])

    /// The data folder inside `support`, migrated if needed. Never loses
    /// data: when the move cannot be done safely the old folder is used.
    static func resolve(in support: URL) -> URL {
        let fm = FileManager.default
        let new = support.appendingPathComponent(name, isDirectory: true)
        let old = support.appendingPathComponent(oldName, isDirectory: true)
        // The symlink an early Cherry build left behind.
        if (try? fm.destinationOfSymbolicLink(atPath: support.appendingPathComponent(oldName).path)) != nil {
            try? fm.removeItem(atPath: support.appendingPathComponent(oldName).path)
        }
        guard fm.fileExists(atPath: old.path) else { return new }
        if fm.fileExists(atPath: new.path) {
            let inside = (try? fm.contentsOfDirectory(atPath: new.path)) ?? []
            // Cherry already holds a board: it is the truth, whatever an
            // older build has put into a new Yatt since.
            if inside.contains("spaces") || inside.contains("settings.json") { return new }
            // Only a stray socket counts as empty; anything else is unclear.
            guard inside.allSatisfy({ $0 == "mcp.sock" }) else { return old }
            try? fm.removeItem(at: new)
        }
        do {
            try fm.moveItem(at: old, to: new)
        } catch {
            NSLog("Cherry: data folder move failed (%@), using Yatt", error.localizedDescription)
            return old
        }
        return new
    }

    static var path: String { url.path }
}

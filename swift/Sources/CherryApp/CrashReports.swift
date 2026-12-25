import AppKit

/// The crash reports macOS writes for the app (~/Library/Logs/DiagnosticReports):
/// a new one since the last launch offers itself for sharing, and the week-old
/// ones are erased (owner 2026-12-18).
enum CrashReports {
    /// The same week the deleted notes' trash lives (owner 2026-12-18).
    static let ttl: TimeInterval = 7 * 24 * 60 * 60

    private static let seenKey = "lastCrashReportSeen"

    static var directory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
    }

    /// The app's reports, oldest first.
    static func reports() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        return files
            .filter { ($0.lastPathComponent.hasPrefix("Yatt-") || $0.lastPathComponent.hasPrefix("Cherry-")) && $0.pathExtension == "ips" }
            .sorted { modified($0) < modified($1) }
    }

    /// The report the sharing toast has not offered yet, if any.
    static func unseen() -> URL? {
        let seen = UserDefaults.standard.object(forKey: seenKey) as? Date ?? .distantPast
        return reports().last { modified($0) > seen }
    }

    /// The toast has done its job for the report `url`.
    static func markSeen(_ url: URL) {
        UserDefaults.standard.set(modified(url), forKey: seenKey)
    }

    /// Erase the stale reports at launch (owner 2026-12-18: crash logs do
    /// not pile up either).
    static func purgeStale() {
        let cutoff = Date().addingTimeInterval(-ttl)
        for report in reports() where modified(report) < cutoff {
            try? FileManager.default.removeItem(at: report)
        }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }
}

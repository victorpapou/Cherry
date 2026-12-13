import AppKit

/// Which tasks an agent has just read or changed, and whose sign marks them.
@MainActor
enum AgentPresence {
    static let changed = Notification.Name("yatt.agentTasks")
    private static let clientKey = "yatt.mcp.client"
    private static let stay: TimeInterval = 30
    private static var until: [String: Date] = [:]

    /// The name the agent gave at `initialize`.
    nonisolated static func met(_ name: String) { UserDefaults.standard.set(name, forKey: "yatt.mcp.client") }

    static func shows(_ task: String) -> Bool { until[task].map { $0 > Date() } ?? false }

    static func touch(_ task: String) {
        until[task] = Date().addingTimeInterval(stay)
        NotificationCenter.default.post(name: changed, object: nil)
        let timer = Timer(timeInterval: stay + 0.1, repeats: false) { _ in
            MainActor.assumeIsolated { NotificationCenter.default.post(name: changed, object: nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The agent's own app icon where it is installed; sparkles otherwise.
    static var icon: NSImage {
        let name = (UserDefaults.standard.string(forKey: clientKey) ?? "").lowercased()
        let apps = [
            "claude": "com.anthropic.claudefordesktop", "codex": "com.openai.codex",
            "cursor": "com.todesktop.230313mzl4w4u92",
        ]
        if let id = apps.first(where: { name.contains($0.key) })?.value,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let symbol = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        return NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Агент")?
            .withSymbolConfiguration(symbol) ?? NSImage()
    }
}

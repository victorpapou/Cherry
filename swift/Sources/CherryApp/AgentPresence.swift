import AppKit
import CherryUI

/// Which tasks an agent has just read or changed, and whose sign marks them.
@MainActor
enum AgentPresence {
    static let changed = Notification.Name("cherry.agentTasks")
    private static let clientKey = "cherry.mcp.client"
    private static let stay: TimeInterval = 1.2
    private static var until: [String: Date] = [:]

    /// The name the agent gave at `initialize`.
    nonisolated static func met(_ name: String) { UserDefaults.standard.set(name, forKey: "cherry.mcp.client") }

    static func shows(_ task: String) -> Bool { until[task].map { $0 > Date() } ?? false }

    static func touch(_ task: String) {
        until[task] = Date().addingTimeInterval(stay)
        NotificationCenter.default.post(name: changed, object: nil)
        let timer = Timer(timeInterval: stay + 0.1, repeats: false) { _ in
            MainActor.assumeIsolated { NotificationCenter.default.post(name: changed, object: nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Whose sign marks the task.
    static var icon: NSImage {
        let kind = AgentStickers.kind(of: UserDefaults.standard.string(forKey: clientKey) ?? "")
        let image = AgentStickers.image(kind)
        image.accessibilityDescription = L10n.Agent.presence
        return image
    }
}

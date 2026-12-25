import AppKit
import CryptoKit
import YattFFIBindings

/// Developer flags read from the process environment. `CHERRY_*` is the
/// current spelling; the old `YATT_*` names keep working for local scripts
/// and muscle memory.
enum DevEnvironment {
    static func value(_ name: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        return environment["CHERRY_\(name)"] ?? environment["YATT_\(name)"]
    }

    static func has(_ name: String) -> Bool {
        value(name) != nil
    }
}

/// Anonymous usage counts for TelemetryDeck (owner 2026-12-19). On until
/// switched off in the settings. Only event names and counts
/// ever leave — never a title or a note's text.
@MainActor
enum Telemetry {
    static let key = "cherry.telemetry"
    private static let userKey = "cherry.telemetry.user"
    private static let appID = "2B9852F3-F481-4A34-8F02-ECF8A3530AEA"
    private static let endpoint = URL(string: "https://nom.telemetrydeck.com/v2/")!

    static var enabled: Bool {
        // Only the packed app sends: tests and `swift run` carry no such key.
        get {
            Bundle.main.object(forInfoDictionaryKey: "CHERRYDevBuild") != nil
                && UserDefaults.standard.object(forKey: key) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            if newValue { send("App.opened") } else { queue = [] }
        }
    }

    /// Set while the onboarding's practice board is up: its changes are play.
    static var practice = false

    /// Set while an MCP tool runs: its changes count as the agent's.
    static var byAgent = false

    private static let session = UUID().uuidString
    private(set) static var queue: [[String: Any]] = []
    private static var pending = false

    static func send(_ type: String, count: Int = 1, _ extra: [String: String] = [:]) {
        guard enabled, count > 0 else { return }
        var payload = extra
        payload["source"] = byAgent ? "agent" : "app"
        let info = Bundle.main.infoDictionary
        payload["appVersion"] = info?["CFBundleShortVersionString"] as? String ?? "?"
        queue.append([
            "appID": appID,
            "clientUser": user(),
            "sessionID": session,
            "type": type,
            "floatValue": count,
            "isTestMode": info?["CHERRYDevBuild"] as? Bool ?? true,
            "payload": payload,
        ])
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            MainActor.assumeIsolated { flush() }
        }
    }

    /// A lost batch is lost: counts are not worth a retry store.
    static func flush() {
        pending = false
        guard !queue.isEmpty, let body = try? JSONSerialization.data(withJSONObject: queue) else { return }
        queue = []
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        URLSession.shared.dataTask(with: request).resume()
    }

    /// A random id made on this Mac, hashed: it names no person or machine.
    private static func user() -> String {
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: userKey) ?? UUID().uuidString
        defaults.set(id, forKey: userKey)
        return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The events of one dispatched command; `done` tells a task's state
    /// before it.
    static func events(for command: Command, done: (String) -> Bool) -> [(String, Int)] {
        switch command {
        case .batch(let commands): commands.flatMap { events(for: $0, done: done) }
        case .create: [("Task.created", 1)]
        case .toggle(let id): done(id) ? [] : [("Task.completed", 1)]
        case .setDone(let id, let value): value && !done(id) ? [("Task.completed", 1)] : []
        case .delete(let ids): [("Task.deleted", ids.count)]
        case .move(let ids, _, _): [("Task.moved", ids.count)]
        case .addImage: [("Note.imageAdded", 1)]
        case .addTable: [("Note.tableAdded", 1)]
        case .timerStartPause: [("Timer.startPause", 1)]
        case .timerStop: [("Timer.stopped", 1)]
        case .timerSkip: [("Timer.skipped", 1)]
        default: []
        }
    }
}

import AppKit
import YattFFIBindings
import YattUI

/// The settings as one `yatt.json` in iCloud Drive (owner 2026-12-13), the
/// same on every Mac. Without iCloud Drive it sits next to the data.
struct SyncedSettings: Codable, Equatable {
    var theme: String
    var accent: String
    var treeStyle: String
    var phaseSound: Bool
    var autoMoveDone: Bool
    var workingColumn: String
    var workSecs, shortBreakSecs, longBreakSecs, longBreakEvery: UInt32
    var autoStartBreaks, autoStartWork: Bool
    var spaceIcons: [String: String]? = nil
    var phaseSoundName: String? = nil
    var spaceAccent: [String]? = nil
}

/// Which way to carry a change: the file's, if it moved since the last look,
/// else this Mac's.
enum SettingsMerge: Equatable {
    case none, take(SyncedSettings), write(SyncedSettings)

    static func decide(file: SyncedSettings?, here: SyncedSettings, last: SyncedSettings?) -> SettingsMerge {
        guard let file else { return .write(here) }
        if file != last { return .take(file) }
        return here == last ? .none : .write(here)
    }
}

@MainActor
final class SettingsSync {
    private static let lastKey = "yatt.syncedSettings"
    private let store: BoardStore
    private let url: URL
    private var running = false

    static func fileURL(fallback: URL) -> URL {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let folder = FileManager.default.fileExists(atPath: drive.path)
            ? drive.appendingPathComponent("Yatt", isDirectory: true) : fallback
        return folder.appendingPathComponent("yatt.json")
    }

    init(store: BoardStore, url: URL) {
        self.store = store
        self.url = url
    }

    func start() {
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.willTerminateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
        // Changes made here, and ones iCloud brings while the app sits open.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        sync()
    }

    func sync() {
        guard !running else { return }
        running = true
        defer { running = false }
        let files = FileManager.default
        var file: SyncedSettings?
        if files.fileExists(atPath: url.path) {
            // Unreadable or half-written: leave it alone.
            guard let data = try? Data(contentsOf: url),
                  let read = try? JSONDecoder().decode(SyncedSettings.self, from: data)
            else { return }
            file = read
        } else if files.fileExists(atPath: url.deletingLastPathComponent()
            .appendingPathComponent(".yatt.json.icloud").path)
        {
            // Not downloaded yet.
            try? files.startDownloadingUbiquitousItem(at: url)
            return
        }
        let defaults = UserDefaults.standard
        let last = defaults.data(forKey: Self.lastKey)
            .flatMap { try? JSONDecoder().decode(SyncedSettings.self, from: $0) }
        let synced: SyncedSettings
        switch SettingsMerge.decide(file: file, here: here, last: last) {
        case .none:
            return
        case .take(let settings):
            guard apply(settings) else { return }
            synced = settings
        case .write(let settings):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoder.encode(settings).write(to: url, options: .atomic)
            } catch {
                return
            }
            synced = settings
        }
        defaults.set(try? JSONEncoder().encode(synced), forKey: Self.lastKey)
    }

    private var here: SyncedSettings {
        let settings = store.settings
        let timer = settings.timer
        return SyncedSettings(
            theme: AppTheme.current.rawValue, accent: AccentChoice.current.rawValue,
            treeStyle: TreeStyle.current.rawValue, phaseSound: PomodoroNotifications.playsSound,
            autoMoveDone: settings.autoMoveDone, workingColumn: settings.workingColumn.value,
            workSecs: timer.workSecs, shortBreakSecs: timer.shortBreakSecs,
            longBreakSecs: timer.longBreakSecs, longBreakEvery: timer.longBreakEvery,
            autoStartBreaks: timer.autoStartBreaks, autoStartWork: timer.autoStartWork,
            spaceIcons: SpaceIcons.chosen.isEmpty ? nil : SpaceIcons.chosen,
            phaseSoundName: PomodoroNotifications.soundName,
            spaceAccent: SpaceAccent.chosen.isEmpty ? nil : SpaceAccent.chosen
        )
    }

    /// False if the core refused (a pomodoro is running): tried again later.
    private func apply(_ new: SyncedSettings) -> Bool {
        let old = here
        guard new != old else { return true }
        var commands: [Command] = []
        if new.autoMoveDone != old.autoMoveDone {
            commands.append(.setAutoMoveDone(enabled: new.autoMoveDone))
        }
        if new.workingColumn != old.workingColumn,
           let column = ColumnId.all.first(where: { $0.value == new.workingColumn })
        {
            commands.append(.setWorkingColumn(column: column))
        }
        let timer = TimerSettings(
            workSecs: new.workSecs, shortBreakSecs: new.shortBreakSecs,
            longBreakSecs: new.longBreakSecs, longBreakEvery: new.longBreakEvery,
            autoStartBreaks: new.autoStartBreaks, autoStartWork: new.autoStartWork
        )
        if timer != store.settings.timer { commands.append(.setTimerSettings(settings: timer)) }
        if !commands.isEmpty, (try? store.dispatch(commands)) == nil { return false }

        let defaults = UserDefaults.standard
        defaults.set(new.theme, forKey: AppTheme.key)
        defaults.set(new.accent, forKey: AccentChoice.key)
        defaults.set(new.treeStyle, forKey: TreeStyle.key)
        defaults.set(new.phaseSound, forKey: PomodoroNotifications.soundKey)
        if let ids = new.spaceAccent { defaults.set(ids, forKey: SpaceAccent.key) }
        SpaceAccent.apply(store.spaces, current: store.currentSpace)
        if let name = new.phaseSoundName { defaults.set(name, forKey: PomodoroNotifications.soundNameKey) }
        if let icons = new.spaceIcons { defaults.set(icons, forKey: SpaceIcons.key) }
        AppTheme.current.apply()
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        NSApp.windows.compactMap(\.contentView).forEach(redraw)
        return true
    }
}

import AppKit
import SwiftUI
import YattFFIBindings
import CherryUI

/// Time by task, read from the core's `timelog.jsonl`.
enum DayLog {
    private struct Line: Decodable {
        let type: String
        let task_id: String?
        let session_id: String?
        let started_at: String
        let ended_at: String?
    }

    static func date(_ text: String) -> Date? {
        // The core writes nanoseconds; the parser wants none.
        let plain = text.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }

    /// Milliseconds by task inside `day`; an open entry counts up to `now`.
    static func spent(_ log: String, on day: DateInterval, now: Date) -> [String: Int] {
        var entries: [String: (task: String, start: Date, end: Date?)] = [:]
        var closed: [(task: String, start: Date, end: Date?)] = []
        let decoder = JSONDecoder()
        for text in log.split(separator: "\n") {
            guard let line = try? decoder.decode(Line.self, from: Data(text.utf8)), line.type == "entry",
                  let task = line.task_id, let session = line.session_id, let start = date(line.started_at)
            else { continue }
            let key = task + "/" + session
            if let end = line.ended_at.flatMap(date) {
                if let open = entries.removeValue(forKey: key) { closed.append((open.task, open.start, end)) }
            } else {
                if let open = entries[key] { closed.append(open) }
                entries[key] = (task, start, nil)
            }
        }
        var spent: [String: Int] = [:]
        for entry in closed + Array(entries.values) {
            let from = max(entry.start, day.start)
            let to = min(entry.end ?? now, day.end)
            if to > from { spent[entry.task, default: 0] += Int(to.timeIntervalSince(from) * 1000) }
        }
        return spent
    }

    /// Whole minutes, to the nearest `step`; time spent is never rounded away.
    static func minutes(_ ms: Int, step: Int) -> Int {
        guard ms > 0 else { return 0 }
        let exact = Double(ms) / 60_000
        guard step > 0 else { return Int(exact.rounded()) }
        return max(step, Int((exact / Double(step)).rounded()) * step)
    }

    static func text(_ minutes: Int) -> String {
        minutes < 60 ? L10n.Duration.minutesShort(minutes) : L10n.Duration.hoursMinutesShort(minutes / 60, "\(minutes % 60)")
    }
}

@MainActor
final class TimeLogModel: ObservableObject {
    struct Item: Identifiable {
        let id: String
        let title: String
        let ms: Int
    }

    @Published var daysAgo = 0 { didSet { reload() } }
    @Published private(set) var items: [Item] = []
    private let store: BoardStore
    private let dataDir: URL

    init(store: BoardStore, dataDir: URL) {
        self.store = store
        self.dataDir = dataDir
        reload()
    }

    var day: Date { Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date() }

    var title: String {
        day.formatted(.dateTime.day().month(.wide).weekday(.wide).locale(Locale(identifier: "ru_RU")))
    }

    func reload() {
        guard let interval = Calendar.current.dateInterval(of: .day, for: day) else { return }
        // Every space keeps a log of its own.
        let spaces = dataDir.appendingPathComponent("spaces")
        let logs = [dataDir] + ((try? FileManager.default.contentsOfDirectory(
            at: spaces, includingPropertiesForKeys: nil
        )) ?? [])
        let text = logs.compactMap {
            try? String(contentsOf: $0.appendingPathComponent("timelog.jsonl"), encoding: .utf8)
        }.joined(separator: "\n")
        let spent = DayLog.spent(text, on: interval, now: Date())
        var titles: [String: String] = [:]
        for column in ColumnId.all {
            for row in store.snapshot(column) { titles[row.taskId] = row.title }
        }
        var named = spent.compactMap { id, ms in titles[id].map { Item(id: id, title: $0, ms: ms) } }
            .sorted { $0.ms > $1.ms }
        let rest = spent.filter { titles[$0.key] == nil }.values.reduce(0, +)
        if rest > 0 { named.append(Item(id: "", title: L10n.TimeLog.others, ms: rest)) }
        items = named
    }

    func total(step: Int) -> Int { items.reduce(0) { $0 + DayLog.minutes($1.ms, step: step) } }

    func report(step: Int) -> String {
        let lines = items.map { "\($0.title) — \(DayLog.text(DayLog.minutes($0.ms, step: step)))" }
        return ([title] + lines + [L10n.TimeLog.reportTotal(DayLog.text(total(step: step)))]).joined(separator: "\n")
    }

    func csv(step: Int) -> String {
        let lines = items.map {
            "\"\($0.title.replacingOccurrences(of: "\"", with: "\"\""))\",\(DayLog.minutes($0.ms, step: step))"
        }
        return ([L10n.TimeLog.csvHeader] + lines).joined(separator: "\n") + "\n"
    }
}

/// A property as Notion lists them: a grey sign and name, then the value.
struct PropertyRow: View {
    let symbol: String
    let name: String
    let value: String
    var nameWidth: CGFloat = 150

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // The sign stands in the checkbox's column, the name starts where
            // the subtasks' words do.
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(name)
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: nameWidth, alignment: .leading)
            Text(value).monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .frame(minHeight: 26)
    }
}

struct CopyButton: View {
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            Clipboard.board.clearContents()
            Clipboard.board.setString(text(), forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Label {
                Text(L10n.Common.copy)
            } icon: {
                SwapIcon(symbol: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16)
            }
        }
    }
}

private struct TimeLogView: View {
    @ObservedObject var model: TimeLogModel
    @AppStorage("cherry.logRounding") private var step = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { model.daysAgo += 1 } label: { Image(systemName: "chevron.left") }
                Button { model.daysAgo -= 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(model.daysAgo == 0)
                Text(model.title).font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            PropertyRow(symbol: "sum", name: L10n.Common.total, value: DayLog.text(model.total(step: step)), nameWidth: 200)
            HStack(spacing: 8) {
                Label(L10n.TimeLog.round, systemImage: "circle.dashed")
                    .foregroundStyle(.secondary).font(.system(size: 13))
                    .frame(width: 200, alignment: .leading)
                Picker("", selection: $step) {
                    Text(L10n.TimeLog.roundOff).tag(0)
                    Text(L10n.TimeLog.round5).tag(5)
                    Text(L10n.TimeLog.round10).tag(10)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Divider()
            if model.items.isEmpty {
                Text(L10n.TimeLog.empty)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.items) { item in
                            PropertyRow(
                                symbol: "checkmark.square", name: item.title,
                                value: DayLog.text(DayLog.minutes(item.ms, step: step)), nameWidth: 200
                            )
                        }
                    }
                }
                .footMelt()
            }
            HStack {
                CopyButton { model.report(step: step) }
                Button(L10n.TimeLog.saveCSV) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "Cherry-\(model.day.formatted(.iso8601.year().month().day())).csv"
                    if panel.runModal() == .OK, let url = panel.url {
                        do {
                            try model.csv(step: step).write(to: url, atomically: true, encoding: .utf8)
                        } catch {
                            NSSound.beep()
                        }
                    }
                }
            }
            .disabled(model.items.isEmpty)
        }
        .padding(16)
        .frame(minWidth: 440, minHeight: 400)
    }
}

@MainActor
final class TimeLogWindow {
    private var window: NSWindow?

    /// Whether the log stands open now.
    var isOpen: Bool { window?.isVisible == true }
    private var model: TimeLogModel?

    func show(store: BoardStore, dataDir: URL) {
        let model = TimeLogModel(store: store, dataDir: dataDir)
        self.model = model
        let window = self.window ?? {
            let made = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 480),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            made.title = L10n.TimeLog.title
            made.isReleasedWhenClosed = false
            made.center()
            // Where it stood, it stands again (owner 2026-12-15).
            made.setFrameAutosaveName("TimeLog")
            return made
        }()
        self.window = window
        window.contentViewController = NSHostingController(rootView: TimeLogView(model: model))
        window.makeKeyAndOrderFront(nil)
    }
}

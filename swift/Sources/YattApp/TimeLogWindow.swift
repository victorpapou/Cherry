import AppKit
import SwiftUI
import YattFFIBindings
import YattUI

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
        minutes < 60 ? "\(minutes) м" : "\(minutes / 60) ч \(minutes % 60) м"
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
    private let file: URL

    init(store: BoardStore, dataDir: URL) {
        self.store = store
        file = dataDir.appendingPathComponent("timelog.jsonl")
        reload()
    }

    var day: Date { Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date() }

    var title: String {
        day.formatted(.dateTime.day().month(.wide).weekday(.wide).locale(Locale(identifier: "ru_RU")))
    }

    func reload() {
        guard let interval = Calendar.current.dateInterval(of: .day, for: day) else { return }
        let spent = DayLog.spent(
            (try? String(contentsOf: file, encoding: .utf8)) ?? "", on: interval, now: Date()
        )
        var titles: [String: String] = [:]
        for column in ColumnId.all {
            for row in store.snapshot(column) { titles[row.taskId] = row.title }
        }
        var named = spent.compactMap { id, ms in titles[id].map { Item(id: id, title: $0, ms: ms) } }
            .sorted { $0.ms > $1.ms }
        let rest = spent.filter { titles[$0.key] == nil }.values.reduce(0, +)
        if rest > 0 { named.append(Item(id: "", title: "Другие спейсы и удалённые", ms: rest)) }
        items = named
    }

    func total(step: Int) -> Int { items.reduce(0) { $0 + DayLog.minutes($1.ms, step: step) } }

    func report(step: Int) -> String {
        let lines = items.map { "\($0.title) — \(DayLog.text(DayLog.minutes($0.ms, step: step)))" }
        return ([title] + lines + ["Всего: \(DayLog.text(total(step: step)))"]).joined(separator: "\n")
    }

    func csv(step: Int) -> String {
        let lines = items.map {
            "\"\($0.title.replacingOccurrences(of: "\"", with: "\"\""))\",\(DayLog.minutes($0.ms, step: step))"
        }
        return (["Задача,Минуты"] + lines).joined(separator: "\n") + "\n"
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
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Label {
                Text("Скопировать")
            } icon: {
                SwapIcon(symbol: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16)
            }
        }
    }
}

private struct TimeLogView: View {
    @ObservedObject var model: TimeLogModel
    @AppStorage("yatt.logRounding") private var step = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { model.daysAgo += 1 } label: { Image(systemName: "chevron.left") }
                Button { model.daysAgo -= 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(model.daysAgo == 0)
                Text(model.title).font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            PropertyRow(symbol: "sum", name: "Всего", value: DayLog.text(model.total(step: step)), nameWidth: 200)
            HStack(spacing: 8) {
                Label("Округлять", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary).font(.system(size: 13))
                    .frame(width: 200, alignment: .leading)
                Picker("", selection: $step) {
                    Text("нет").tag(0)
                    Text("5 м").tag(5)
                    Text("10 м").tag(10)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Divider()
            if model.items.isEmpty {
                Text("В этот день время не считалось")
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
            }
            HStack {
                CopyButton { model.report(step: step) }
                Button("Сохранить CSV…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "yatt-\(model.day.formatted(.iso8601.year().month().day())).csv"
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
            made.title = "Лог времени"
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

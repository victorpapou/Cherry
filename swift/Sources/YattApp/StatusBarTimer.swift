import AppKit
import SwiftUI
import YattFFIBindings

/// The timer in the system's menu bar: a pomodoro is a tomato whose pie runs
/// out, the stopwatch its minutes. A click drops a small panel with the clock,
/// its buttons, the choice of timer and the tasks being worked on; a right
/// click a plain menu (owner 2026-12-14). The button redraws only when the
/// minute, the phase or the state changes.
// CUSTOM-VIEW: AppKit has no control for a progress disc inside an
// NSStatusItem — the tomato is drawn into an NSImage.
@MainActor
final class StatusBarTimer: NSObject, NSPopoverDelegate {
    struct TaskRow: Identifiable {
        let id: String
        let taskId: String
        let title: String
        let totalMs: Int64
    }

    var onOpenWindow: (() -> Void)?
    var onSettings: (() -> Void)?
    var onStart: ((Mode) -> Void)?
    var onPauseResume: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkip: (() -> Void)?
    var onTaskTap: ((String) -> Void)?
    var onTaskDone: ((String) -> Void)?

    private static let modeKey = "yatt.menuTimer"
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let engine: TimerEngine
    private var lastKey: TimerLookKey?
    private let popover = NSPopover()
    private var ticker: Timer?
    private let model = MenuModel()

    init(engine: TimerEngine) {
        self.engine = engine
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        model.stopwatch = UserDefaults.standard.bool(forKey: Self.modeKey)
        let host = NSHostingController(rootView: MenuPanel(model: model, owner: self))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.image = Self.tomato(fill: 1, rest: true, pause: false)
    }

    /// Publishes a new timer state and the tracked tasks.
    func update(state: TimerState, tasks: [TaskRow]) {
        model.state = state
        model.tasks = tasks
        let key = TimerLookKey(state)
        if key != lastKey {
            lastKey = key
            redraw(state)
        }
    }

    // MARK: - Button

    private func redraw(_ state: TimerState) {
        guard let button = statusItem.button else { return }
        let look = TimerLook(state)
        button.image = look.disc.map {
            Self.tomato(fill: $0, rest: state.phase == .idle, pause: state.phase != .work && state.phase != .idle)
        }
        button.appearsDisabled = look.dimmed
        // Monospaced digits so «1 ч 05 мин» does not wiggle.
        button.attributedTitle = look.label.map { label in
            NSAttributedString(
                string: (look.disc != nil ? " " : "") + label,
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]
            )
        } ?? NSAttributedString(string: "")
    }

    /// A tomato as a pie chart: what is left of the phase, red at work and
    /// green on a break; at rest a plain template outline.
    static func tomato(fill: Double, rest: Bool, pause: Bool) -> NSImage {
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let centre = NSPoint(x: side / 2, y: side / 2 - 1)
            let radius: CGFloat = 7.5
            let body = NSBezierPath(ovalIn: NSRect(
                x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius
            ))
            let red: NSColor = rest ? .black : pause ? .systemGreen : .systemRed
            red.withAlphaComponent(rest ? 0.2 : 0.28).setFill()
            body.fill()
            if rest {
                NSColor.black.setStroke()
                body.lineWidth = 1.5
                body.stroke()
            } else {
                let wedge = NSBezierPath()
                wedge.move(to: centre)
                wedge.appendArc(
                    withCenter: centre, radius: radius, startAngle: 90, endAngle: 90 - 360 * fill, clockwise: true
                )
                wedge.close()
                red.setFill()
                wedge.fill()
            }
            // The stalk and two leaves on top.
            (rest ? NSColor.black : .systemGreen).setFill()
            let top = centre.y + radius
            let leaves = NSBezierPath()
            leaves.move(to: NSPoint(x: centre.x, y: top - 1.5))
            for point in [(-4.5, 0.5), (-1.2, 0.3), (0, 3.2), (1.2, 0.3), (4.5, 0.5)] {
                leaves.line(to: NSPoint(x: centre.x + point.0, y: top + point.1))
            }
            leaves.close()
            leaves.fill()
            return true
        }
        image.isTemplate = rest
        return image
    }

    // MARK: - Clicks

    @objc private func clicked() {
        guard let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.close()
            showMenu(on: button)
            return
        }
        if popover.isShown { return popover.close() }
        model.state = engine.readState()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // The exact time ticks only while the panel is open.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.state = self.engine.readState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func popoverDidClose(_ notification: Notification) {
        ticker?.invalidate()
        ticker = nil
    }

    private func showMenu(on button: NSStatusBarButton) {
        let menu = NSMenu()
        let state = engine.readState()
        func add(_ title: String, _ key: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        add("Открыть Yatt", "o", #selector(openClicked))
        add("Настройки…", ",", #selector(settingsClicked))
        menu.addItem(.separator())
        if state.phase == .idle {
            add("Начать помидор", "p", #selector(pomodoroClicked))
            add("Начать таймер", "t", #selector(stopwatchClicked))
        } else {
            add(state.isRunning ? "Пауза" : "Продолжить", "p", #selector(pauseClicked))
            add("Стоп", ".", #selector(stopClicked))
        }
        menu.addItem(.separator())
        add("Завершить Yatt", "q", #selector(quitClicked))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    fileprivate func start(_ mode: Mode) {
        model.stopwatch = mode == .stopwatch
        UserDefaults.standard.set(model.stopwatch, forKey: Self.modeKey)
        onStart?(mode)
        model.state = engine.readState()
    }

    /// The other timer chosen: a running one gives way to it.
    fileprivate func choose(stopwatch: Bool) {
        let mode: Mode = stopwatch ? .stopwatch : .pomodoro
        if let state = model.state, state.phase != .idle, state.mode != mode {
            onStop?()
            start(mode)
        } else {
            model.stopwatch = stopwatch
            UserDefaults.standard.set(stopwatch, forKey: Self.modeKey)
        }
    }

    fileprivate func play() {
        if model.state?.phase ?? .idle == .idle {
            start(model.stopwatch ? .stopwatch : .pomodoro)
        } else {
            onPauseResume?()
            model.state = engine.readState()
        }
    }

    fileprivate func stop() {
        onStop?()
        model.state = engine.readState()
    }

    fileprivate func skip() {
        onSkip?()
        model.state = engine.readState()
    }

    fileprivate func open(_ task: String) {
        popover.close()
        onTaskTap?(task)
    }

    fileprivate func openWindow() {
        popover.close()
        onOpenWindow?()
    }

    @objc private func openClicked() { onOpenWindow?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func pomodoroClicked() { start(.pomodoro) }
    @objc private func stopwatchClicked() { start(.stopwatch) }
    @objc private func pauseClicked() { onPauseResume?() }
    @objc private func stopClicked() { onStop?() }
    @objc private func quitClicked() { NSApp.terminate(nil) }
}

@MainActor
final class MenuModel: ObservableObject {
    @Published var state: TimerState?
    @Published var tasks: [StatusBarTimer.TaskRow] = []
    @Published var stopwatch = false
}

/// The panel under the menu bar button.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    weak var owner: StatusBarTimer?

    private var idle: Bool { model.state?.phase ?? .idle == .idle }
    private var stopwatch: Bool { idle ? model.stopwatch : model.state?.mode == .stopwatch }

    private var clock: String {
        guard let state = model.state, !idle else { return stopwatch ? "00:00" : "--:--" }
        return formatClock(state.mode == .stopwatch ? state.elapsedMs : state.remainingMs ?? 0)
    }

    private var phase: String {
        guard let state = model.state, !idle else { return "Готов" }
        if !state.isRunning { return "Пауза" }
        if state.mode == .stopwatch { return "Идёт таймер" }
        return state.phase == .work ? "Работа" : "Перерыв"
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: Binding(get: { stopwatch }, set: { owner?.choose(stopwatch: $0) })) {
                Text("Помидор").tag(false)
                Text("Таймер").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(clock).font(.system(size: 30, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                    Text(phase).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if !idle {
                    round("stop.fill", "Стоп") { owner?.stop() }
                    if !stopwatch { round("forward.end.fill", "Пропустить") { owner?.skip() } }
                }
                round(model.state?.isRunning == true ? "pause.fill" : "play.fill", "Пуск и пауза", main: true) {
                    owner?.play()
                }
                .keyboardShortcut(.space, modifiers: [])
            }
            Divider()
            if model.tasks.isEmpty {
                Text("Нет задач в рабочей колонке").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.tasks) { task in
                            MenuTask(task: task, done: { owner?.onTaskDone?(task.id) }, open: { owner?.open(task.taskId) })
                        }
                    }
                }
                .frame(height: min(CGFloat(model.tasks.count) * 30, 240))
            }
            Button("Открыть Yatt") { owner?.openWindow() }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 280)
    }

    private func round(_ symbol: String, _ name: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SwapIcon(symbol: symbol)
                .font(.system(size: main ? 15 : 11, weight: .bold))
                .foregroundStyle(main ? Color.white : Color.primary)
                .frame(width: main ? 40 : 28, height: main ? 40 : 28)
                .background(main ? Color.accentColor : Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

private struct MenuTask: View {
    let task: StatusBarTimer.TaskRow
    let done: () -> Void
    let open: () -> Void
    @State private var over = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: done) {
                Image(systemName: "square").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help("Готово")
            Button(action: open) {
                HStack {
                    Text(task.title).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(formatDuration(task.totalMs)).font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6).frame(height: 28)
        .background(Color.primary.opacity(over ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { over = $0 }
    }
}

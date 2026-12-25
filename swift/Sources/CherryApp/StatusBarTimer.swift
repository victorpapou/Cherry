import AppKit
import SwiftUI
import YattFFIBindings
import CherryUI

/// The timer in the system's menu bar: a pomodoro is a circle that fills like
/// a pie, the stopwatch a dial with two hands. A click drops a small panel with the clock,
/// its buttons, the choice of timer and the tasks being worked on; a right
/// click a plain menu (owner 2026-12-14). The button redraws only when the
/// minute, the phase or the state changes; every second only while the
/// stopwatch runs, for its minute hand (owner 2026-12-24).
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
    var onUndo: ((_ redo: Bool) -> Void)?
    /// The panel is about to show: its tasks must be the board's of now.
    var onOpen: (() -> Void)?
    private var keys: Any?

    /// The button's sign: which timer, its phase and how far it has gone.
    private struct Look: Equatable {
        var stopwatch: Bool
        var phase: Phase
        var done: CGFloat = 0

        var face: TomatoIcon.Face { stopwatch ? .watch(done) : .pie(done) }
    }

    private struct Turning {
        let from: TomatoIcon.Face
        let launch: Bool
        var time: CGFloat = 0

        /// The new state is already coming out of the circle.
        var isOpen: Bool { time >= TomatoTurn.opening(of: launch ? TomatoTurn.launch : TomatoTurn.round) }
    }

    private static let modeKey = "cherry.menuTimer"
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let engine: TimerEngine
    private var lastKey: TimerLookKey?
    private var paused: CGFloat = 0
    /// What the button shows, and what it should: they differ only while the
    /// tail of an earlier change is still on its way.
    private var shown: Look
    private var wanted: Look
    private var turning: Turning?
    private var nod: CGFloat = 0
    /// The running stopwatch at the last reading, for the hands between readings.
    private var watch: (hours: CGFloat, at: CFTimeInterval)?
    private var second: Timer?
    private let popover = NSPopover()
    private var ticker: Timer?
    private let model = MenuModel()

    init(engine: TimerEngine) {
        self.engine = engine
        shown = Look(stopwatch: UserDefaults.standard.bool(forKey: Self.modeKey), phase: .idle)
        wanted = shown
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
        turn(from: shown.face, launch: true)
    }

    /// The column whose tasks the timer counts.
    func show(column: ColumnPresentation) {
        if model.column != column { model.column = column }
    }

    /// Publishes a new timer state and the tracked tasks.
    func update(state: TimerState, tasks: [TaskRow]) {
        // A timer just started, here or in the window, is the one to show.
        if state.phase != .idle, model.state?.phase ?? .idle == .idle || model.state?.mode != state.mode {
            model.stopwatch = state.mode == .stopwatch
        }
        model.state = state
        model.tasks = tasks
        let key = TimerLookKey(state)
        if key != lastKey {
            lastKey = key
            redraw(state)
        }
    }

    // MARK: - Button

    /// A sign alone, nothing to read beside it (owner 2026-12-14).
    private func redraw(_ state: TimerState) {
        guard let button = statusItem.button else { return }
        button.appearsDisabled = false
        let pause: CGFloat = state.phase != .idle && !state.isRunning ? 1 : 0
        Glide.value(
            self, "paused", from: paused, to: pause, law: Motion.normal.eased,
            apply: { [weak self] in
                self?.paused = $0
                self?.paint()
            }
        )
        var look = Look(stopwatch: state.phase == .idle ? model.stopwatch : state.mode == .stopwatch, phase: state.phase)
        if state.phase != .idle {
            // The pie fills with what has passed.
            look.done = look.stopwatch
                ? CGFloat(state.elapsedMs) / 3_600_000
                : CGFloat(1 - (TimerLook(state).disc ?? 1))
        }
        let runs = look.stopwatch && state.phase != .idle && state.isRunning
        watch = runs ? (look.done, CACurrentMediaTime()) : nil
        tickHands(runs)
        follow(look)
    }

    /// The short hand goes round in a minute: a step a second, and only while
    /// the stopwatch runs.
    private func tickHands(_ on: Bool) {
        guard on != (second != nil) else { return }
        second?.invalidate()
        second = nil
        guard on else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let watch = self.watch, self.wanted.stopwatch else { return }
                var look = self.wanted
                look.done = watch.hours + CGFloat(CACurrentMediaTime() - watch.at) / 3600
                self.follow(look)
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        second = timer
    }

    /// Shows a new look. Another timer, or a phase that starts over, comes in
    /// with the tail's turn; the hands and the pie just move on. A change in
    /// the middle of a turn joins it while the circle is whole, and waits for
    /// its end once the circle has opened.
    private func follow(_ look: Look) {
        wanted = look
        let another = look.stopwatch != shown.stopwatch || (look.phase != shown.phase && shown.done > 0)
        if let turning, turning.isOpen, another { return }
        let old = shown.face
        shown = look
        if another, turning == nil { turn(from: old, launch: false) } else { paint() }
    }

    /// The logo's tail goes round the circle and hides behind it.
    private func turn(from old: TomatoIcon.Face, launch: Bool) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return paint() }
        turning = Turning(from: old, launch: launch)
        Glide.value(
            self, "turn", from: 0, to: 1, law: EvenLaw(seconds: Motion.Time.tailTurn),
            apply: { [weak self] in
                self?.turning?.time = $0
                self?.paint()
            },
            done: { [weak self] in
                guard let self else { return }
                turning = nil
                follow(wanted)
            }
        )
    }

    /// The circle nods towards what opens under it.
    private func bow() {
        guard turning == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        Glide.value(
            self, "nod", from: 0, to: 1, law: EvenLaw(seconds: Motion.Time.nod),
            apply: { [weak self] in
                let swing = TomatoTurn.nod
                self?.nod = swing[min(Int($0 * CGFloat(swing.count)), swing.count - 1)]
                self?.paint()
            },
            done: { [weak self] in
                self?.nod = 0
                self?.paint()
            }
        )
    }

    private func paint() {
        let stage: TomatoIcon.Stage = turning.map { .turn(from: $0.from, time: $0.time, launch: $0.launch) } ?? .rest(nod: nod)
        statusItem.button?.image = TomatoIcon.image(shown.face, paused: paused, stage: stage)
    }

    // MARK: - Clicks

    @objc private func clicked() {
        guard let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.close()
            bow()
            showMenu(on: button)
            return
        }
        if popover.isShown { return popover.close() }
        bow()
        onOpen?()
        model.state = engine.readState()
        if let state = model.state, state.phase != .idle { model.stopwatch = state.mode == .stopwatch }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Over another app's full screen too.
        if let window = popover.contentViewController?.view.window {
            window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.level = .statusBar
            window.makeKey()
        }
        // ⌘Z and ⇧⌘Z in the panel: by the key itself, whatever the layout.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard event.keyCode == 6, flags == .command || flags == [.command, .shift] else { return event }
            MainActor.assumeIsolated { self?.onUndo?(flags.contains(.shift)) }
            return nil
        }
        // The exact time ticks only while the panel is open.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Publishing an unchanged state would redraw the whole panel.
                let state = self.engine.readState()
                if self.model.state != state { self.model.state = state }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func popoverDidClose(_ notification: Notification) {
        ticker?.invalidate()
        ticker = nil
        keys.map(NSEvent.removeMonitor)
        keys = nil
    }

    private func showMenu(on button: NSStatusBarButton) {
        let menu = NSMenu()
        let state = engine.readState()
        func add(_ title: String, _ key: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        add(L10n.Status.open, "o", #selector(openClicked))
        add(L10n.Status.settings, ",", #selector(settingsClicked))
        menu.addItem(.separator())
        if state.phase == .idle {
            add(L10n.Status.startPomodoro, "p", #selector(pomodoroClicked))
            add(L10n.Status.startTimer, "t", #selector(stopwatchClicked))
        } else {
            add(state.isRunning ? L10n.Common.pause : L10n.Common.resume, "p", #selector(pauseClicked))
            add(L10n.Common.stop, ".", #selector(stopClicked))
        }
        menu.addItem(.separator())
        add(L10n.Status.quit, "q", #selector(quitClicked))
        // As the item's own menu the system places it under the bar; popped up
        // from the button it ran off the screen's top and grew a scroll arrow.
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    fileprivate func start(_ mode: Mode) {
        model.stopwatch = mode == .stopwatch
        UserDefaults.standard.set(model.stopwatch, forKey: Self.modeKey)
        onStart?(mode)
        model.state = engine.readState()
    }

    /// The other tab is only a look at the other timer: whatever goes keeps
    /// going (owner 2026-12-14). The sign follows the choice only at rest.
    fileprivate func choose(stopwatch: Bool) {
        model.stopwatch = stopwatch
        UserDefaults.standard.set(stopwatch, forKey: Self.modeKey)
        if engine.readState().phase == .idle { follow(Look(stopwatch: stopwatch, phase: .idle)) }
    }

    fileprivate func play() {
        let state = engine.readState()
        let mode: Mode = model.stopwatch ? .stopwatch : .pomodoro
        if state.phase != .idle, state.mode == mode {
            onPauseResume?()
            model.state = engine.readState()
        } else {
            // There is one timer: starting the other ends the one that goes.
            if state.phase != .idle { onStop?() }
            start(mode)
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

    /// Active, so that ⌘Z that follows comes here and not to the app behind.
    fileprivate func done(_ id: String) {
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
        onTaskDone?(id)
    }

    fileprivate func open(_ task: String) {
        popover.close()
        onTaskTap?(task)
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
    @Published var column: ColumnPresentation?
}

/// The panel under the menu bar button.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    weak var owner: StatusBarTimer?

    private static let inner = Layout.rowPadX + Layout.listInnerPadX

    private var stopwatch: Bool { model.stopwatch }
    /// Nothing goes on the tab shown: the other timer may.
    private var idle: Bool {
        guard let state = model.state, state.phase != .idle else { return true }
        return (state.mode == .stopwatch) != stopwatch
    }

    private var clock: String {
        guard let state = model.state, !idle else { return stopwatch ? "00:00" : "--:--" }
        return formatClock(state.mode == .stopwatch ? state.elapsedMs : state.remainingMs ?? 0)
    }

    var body: some View {
        VStack(spacing: 12) {
            LensTabs(
                labels: [L10n.Status.pomodoroTab, L10n.Status.timerTab], selected: stopwatch ? 1 : 0,
                width: 280 - 2 * Layout.listPadX, select: { owner?.choose(stopwatch: $0 == 1) }
            )
            .fixedSize()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(clock).font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .frame(height: 26)
                    if let column = model.column { ColumnSign(column: column) }
                }
                // About as tall as the play button beside it.
                .frame(height: 45)
                Spacer()
                if !idle {
                    round("stop.fill", L10n.Common.stop) { owner?.stop() }
                    if !stopwatch { round("forward.end.fill", L10n.Common.skip) { owner?.skip() } }
                }
                round(!idle && model.state?.isRunning == true ? "pause.fill" : "play.fill", L10n.Status.playPause, main: true) {
                    owner?.play()
                }
                .keyboardShortcut(.space, modifiers: [])
            }
            .padding(.horizontal, Self.inner)
            .padding(.vertical, 4)
            // Edge to edge, past the panel's padding.
            Divider().padding(.horizontal, -Layout.listPadX)
            if model.tasks.isEmpty {
                Text(L10n.Status.noTasks).font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28)
            } else {
                ScrollView {
                    VStack(spacing: Layout.rowGap) {
                        ForEach(model.tasks) { task in
                            MenuTask(task: task, done: { owner?.done(task.id) }, open: { owner?.open(task.taskId) })
                        }
                    }
                }
                .footMelt()
                .frame(height: min(CGFloat(model.tasks.count) * (MenuTask.height + Layout.rowGap) - Layout.rowGap, 240))
            }
        }
        // As a column: plates 12 from the edges, what they hold 12 further in.
        .padding(Layout.listPadX)
        .frame(width: 280)
    }

    private func round(_ symbol: String, _ name: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SwapIcon(symbol: symbol)
                .font(.system(size: main ? 15 : 11, weight: .bold))
                .foregroundStyle(main ? Color.white : Color.primary)
                .frame(width: main ? 40 : 28, height: main ? 40 : 28)
                .background(main ? Color(nsColor: Palette.accent) : Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// The column's sign and name, as its header has them, a size down.
private struct ColumnSign: View {
    let column: ColumnPresentation

    var body: some View {
        HStack(spacing: 4) {
            SwapIcon(symbol: column.symbol)
                .font(.system(size: 11))
                .frame(width: 14, height: 14)
            Text(column.title).font(.system(size: 12)).lineLimit(1)
        }
        .foregroundStyle(Color(nsColor: Palette.textSecondary))
        .frame(height: 14)
    }
}

/// A task as a column shows it: the same checkbox, insets, type and the soft
/// continuous plate under the pointer (owner 2026-12-14).
private struct MenuTask: View {
    let task: StatusBarTimer.TaskRow
    let done: () -> Void
    let open: () -> Void
    @State private var over = false
    @State private var pressed = false

    /// One line of the column with its plate's 8 above and below.
    static let height = Typography.taskLineHeight + 2 * Layout.rowPadY

    var body: some View {
        HStack(spacing: Layout.rowTextGap) {
            Button(action: done) {
                BoardCheckbox().frame(width: Layout.checkboxSize, height: Layout.checkboxSize)
                    .allowsHitTesting(false)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(L10n.Common.done)
            Button(action: open) {
                HStack {
                    Text(task.title).font(.system(size: Typography.taskSize)).lineLimit(1)
                    Spacer(minLength: Layout.rowTextGap)
                    Text(formatDuration(task.totalMs)).font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(height: Self.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressReport(pressed: $pressed))
        }
        .padding(.horizontal, Layout.rowPadX + Layout.listInnerPadX)
        .frame(height: Self.height)
        .background(
            Color.primary.opacity(pressed ? 0.09 : over ? 0.05 : 0),
            in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        )
        .animation(.easeOut(duration: Motion.Time.faster), value: over)
        .onHover { over = $0 }
    }
}

private struct PressReport: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, now in pressed = now }
    }
}

/// The very checkbox the columns show.
private struct BoardCheckbox: NSViewRepresentable {
    func makeNSView(context: Context) -> CheckboxView {
        CheckboxView(frame: .zero, state: .unchecked)
    }

    func updateNSView(_ view: CheckboxView, context: Context) {}
}

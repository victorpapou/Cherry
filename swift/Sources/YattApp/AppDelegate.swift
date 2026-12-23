import AppKit
import Sparkle
import UserNotifications
import YattFFIBindings
import YattUI

/// App delegate: opens the Rust core and hosts the board window. All window
/// structure lives in `MainWindowFactory`; this type only owns the data side
/// (core lifetime, flush debounce) and the app menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var scene: MainWindowFactory.Scene?
    private(set) var core: Core?
    private(set) var store: BoardStore?
    private var blocker: Blocker?
    private var settingsSync: SettingsSync?
    var noteWindows: NoteWindows?
    private let timeLogWindow = TimeLogWindow()
    private var dataURL: URL?
    private let listener = CoreListenerBridge()
    private var flushTimer: Timer?

    // Phase 4c: the timer engine, the menu-bar item, the notifications and
    // the two menus/windows around them.
    private var engine: TimerEngine?
    private var statusBar: StatusBarTimer?
    private let notifications = PomodoroNotifications()
    /// The v1 durations popover (GlassMenu + DurationPicker), created lazily
    /// once, as v1 keeps it for the app's lifetime (the quirk: the drums are
    /// not re-synced from the settings window afterwards).
    private var durationsPopover: (menu: GlassMenu, picker: DurationPicker)?
    private var settingsWindow: SettingsWindow?
    /// The notes that stood open at the last quit, waiting for the tasks
    /// to be in (owner 2026-12-15).
    private var pendingNotes: [String] = []
    /// Sparkle's updater with the app's own panel (`UpdateDriver`), retained
    /// for the app's lifetime. The "Проверить обновления…" menu item and the
    /// settings button target the delegate; the daily background check comes
    /// from `SUScheduledCheckInterval`.
    private let updateDriver = UpdateDriver()
    private var updater: SPUUpdater?

    /// The standard panel, in the icon chosen in the settings.
    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: AppIcon.current.image])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSCursor.guardPointer()
        // Hover ink fades through Motion: transparency and hovers are always
        // eased (owner 2026-12-13). HoverShade itself carries no numbers.
        HoverShade.fade = { view, alpha in
            Glide.alpha(view, to: alpha, law: Motion.faster.eased)
        }
        // Light and dark themes follow the system (owner decision 2026-12-11,
        // part 3); every color is a semantic system color, no forced look.
        AppTheme.current.apply()
        AppIcon.current.apply()
        // Start Sparkle before the menu exists, so the app menu can point its
        // "Проверить обновления…" item at the delegate. The updater speaks
        // through the app's own plate (UpdatePanel), not Sparkle's alert.
        updateDriver.hostWindow = { [weak self] in self?.panelHost() }
        updateDriver.prepareWindow = { [weak self] in self?.showMainWindow() }
        let updater = SPUUpdater(
            hostBundle: Bundle.main,
            applicationBundle: Bundle.main,
            userDriver: updateDriver,
            delegate: updateDriver
        )
        self.updater = updater
        do {
            try updater.start()
            // The badge learns of a new version at launch and every hour after.
            let probe: @MainActor () -> Void = { [weak updater] in
                guard let updater, !updater.sessionInProgress else { return }
                updater.checkForUpdateInformation()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { probe() }
            Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
                MainActor.assumeIsolated { probe() }
            }
        } catch {
            // A bare executable has no feed or key in Info.plist; the app
            // bundle always starts.
            NSLog("Cherry: Sparkle did not start — %@", error.localizedDescription)
        }
        // Dev aid: the badge as if a newer version were out.
        if ProcessInfo.processInfo.environment["YATT_UPDATE_BADGE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UpdateStatus.available = true }
        }
        installMainMenu()
        PicturePreview.shared.install()

        let dataDir = DataFolder.path
        if let mode = Onboarding.mode(
            arguments: CommandLine.arguments, dataDir: dataDir, defaults: .standard
        ) {
            let onboarding = Onboarding(mode: mode) { [weak self] _ in
                // To the eye one window: the board takes the practice
                // one's place at once (owner 2026-12-20).
                let practice = self?.scene?.window
                self?.onboarding = nil
                self?.scene = nil
                self?.launchBoard()
                if let practice, let window = self?.scene?.window {
                    window.setFrame(practice.frame, display: true)
                }
                practice?.animationBehavior = .none
                practice?.orderOut(nil)
            }
            self.onboarding = onboarding
            // ⌘Z and the Dock reach the practice board while it is up.
            onboarding.onScene = { [weak self] in self?.scene = $0 }
            onboarding.start()
            return
        }
        launchBoard()
    }

    private var onboarding: Onboarding?

    /// «Показать онбординг»: the app starts again with it.
    @objc func showOnboardingAgain(_ sender: Any?) {
        guard onboarding == nil else { return showMainWindow() }
        let setup = NSWorkspace.OpenConfiguration()
        setup.createsNewApplicationInstance = true
        setup.arguments = ["--onboarding-replay"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: setup) { app, _ in
            guard app != nil else { return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let onboarding, !hasVisibleWindows else { return true }
        onboarding.showWindow()
        return false
    }

    private func launchBoard() {

        let dataDir = DataFolder.path

        let core = try! Core.open(dataDir: dataDir, listener: listener)
        let store = BoardStore(core: core, listener: listener)
        listener.onColumnsChanged = { [weak self, weak store] columns in
            store?.reload(columns: columns)
            self?.refreshPane()
            self?.noteWindows?.refresh()
            self?.refreshStatusTasks()
            self?.scheduleFlush()
            // The notes that stood open come back once the tasks are in.
            if let pending = self?.pendingNotes, !pending.isEmpty {
                self?.noteWindows?.restore(pending)
                self?.pendingNotes = []
            }
        }

        self.core = core
        self.store = store
        dataURL = URL(fileURLWithPath: dataDir)
        noteWindows = NoteWindows(store: store)
        // The windows that stood open at the last quit come back (owner
        // 2026-12-15); the notes wait for the tasks to be in.
        let openAtQuit = UserDefaults.standard.stringArray(forKey: "openWindowsAtQuit") ?? []
        pendingNotes = openAtQuit.filter { $0.hasPrefix("note-") }.map { String($0.dropFirst(5)) }

        let scene = MainWindowFactory.make(store: store)
        scene.onCheckUpdates = { [weak self] in
            self?.checkForUpdatesAction(nil)
        }
        scene.board.onTaskTap = { [weak self, weak scene] id in
            if FocusMode.isOn,
               let taskId = ColumnId.all.lazy.compactMap({ store.snapshot($0).first { $0.id == id }?.taskId }).first
            {
                self?.noteWindows?.show(taskId)
                return
            }
            // Keep the stable TaskId: the section id changes on a move.
            self?.paneTaskId = ColumnId.all.lazy
                .compactMap { store.snapshot($0).first { $0.id == id }?.taskId }
                .first
            self?.refreshPane()
            scene?.showInspector()
        }
        self.scene = scene
        scene.palette = palette
        palette.commands = { [weak self] in self.map { $0.paletteCommands() + $0.paletteTasks() } ?? [] }
        paneShut = scene.inspectorItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.markOpenTask() }
        }
        scene.board.onPopOut = { [weak self] in
            guard let taskId = self?.paneTaskId else { return NSSound.beep() }
            self?.noteWindows?.show(taskId)
            // It stands in its own window now.
            self?.scene?.inspectorItem.animator().isCollapsed = true
        }
        noteWindows?.onDock = { [weak self] taskId in
            guard let self else { return }
            paneTaskId = taskId
            refreshPane()
            showMainWindow()
            self.scene?.window.deminiaturize(nil)
            self.scene?.showInspector()
        }
        // A note from the library: its space opens, its task stands in the pane.
        scene.onOpenNote = { [weak self, weak scene] note in
            scene?.board.selectSpace(note.spaceId)
            self?.paneTaskId = note.taskId
            self?.refreshPane()
            scene?.showInspector()
        }
        // A note's window lives while its space is the open one.
        scene.onOpenNoteWindow = { [weak self, weak scene] note in
            scene?.board.selectSpace(note.spaceId)
            self?.noteWindows?.show(note.taskId)
        }
        scene.board.onSpaceSwitch = { [weak self] in
            self?.paneTaskId = nil
            self?.refreshPane()
            self?.engine?.refresh(force: true)
        }
        scene.pane.onTick = { [weak board = scene.board] taskId, change in
            guard let board else { return change() }
            board.tick(taskId, change)
        }
        scene.pane.onOpenTask = { [weak self] taskId in
            self?.paneTaskId = taskId
            self?.refreshPane()
        }
        scene.pane.onEscape = { [weak self] in
            if let id = self?.paneTaskId { self?.focusTask(id) }
        }
        scene.show()
        UpdateLock.hostWindow = { [weak self] in self?.panelHost() }
        UpdateLock.update = { [weak self] in self?.checkForUpdatesAction(nil) }
        if FocusMode.isOn { applyFocusMode() }
        Telemetry.send("App.opened")
        // A crash since the last launch offers its report once: the stale
        // logs are erased first, the week keeps nothing forever
        // (owner 2026-12-18).
        // Dev aid: the toast as if the app had just crashed; the value is
        // the delay in seconds («6» — show at 6 s, default 1.5).
        let envToastDelay = ProcessInfo.processInfo.environment["YATT_CRASH_TOAST"]
            .flatMap(Double.init)
        DispatchQueue.main.asyncAfter(deadline: .now() + (envToastDelay ?? 1.5)) { [weak self] in
            MainActor.assumeIsolated {
                CrashReports.purgeStale()
                let report = envToastDelay != nil
                    ? CrashReports.reports().last
                    : CrashReports.unseen()
                guard let report else { return }
                CrashReports.markSeen(report)
                self?.scene?.board.showCrashToast(report, demo: envToastDelay != nil)
            }
        }
        NotificationCenter.default.addObserver(
            forName: FocusMode.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFocusMode() }
        }
        // A space may switch while the settings stand open: their accents
        // follow the store's one value (owner 2026-12-16).
        NotificationCenter.default.addObserver(
            forName: BoardStore.spaceChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSettingsAccent() }
        }

        setUpTimer(core: core, store: store, scene: scene)

        // A minimum build learned earlier holds from the start, feed or not.
        UpdateLock.willLock = { [weak self] in
            self?.noteWindows?.flush()
            self?.scene?.board.flushPendingEdits()
            self?.dispatchTimer(.timerStop)
        }
        UpdateLock.didChange = { if UpdateLock.locked { UpdateStatus.available = true } }
        UpdateLock.refresh()

        let sync = SettingsSync(
            store: store, url: SettingsSync.fileURL(fallback: URL(fileURLWithPath: dataDir))
        )
        sync.start()
        settingsSync = sync

        NotificationCenter.default.addObserver(
            forName: AgentSocket.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.serveAgents() }
        }
        serveAgents()

        // The aux windows that stood open at the last quit come back (owner
        // 2026-12-15); the notes follow on the first reload of the tasks.
        if openAtQuit.contains("settings") { showSettings() }
        if openAtQuit.contains("timeLog"), let dataURL {
            timeLogWindow.show(store: store, dataDir: dataURL)
        }
        noteWindows?.restore(pendingNotes)
        // Back already: or the first change (a tick) opened a closed one
        // again (owner 2026-12-20).
        let back = Set(noteWindows?.openTaskIds ?? [])
        pendingNotes.removeAll { back.contains($0) }
    }

    private var agents: AgentSocket?
    private var web: AgentHTTP?

    /// The agent's way in is there only while its switch is on.
    private func serveAgents() {
        agents?.stop()
        agents = nil
        web?.stop()
        web = nil
        guard UserDefaults.standard.bool(forKey: AgentSocket.key), let store else { return }
        let tools = AgentTools(store: store) { [weak self] in
            self?.noteWindows?.flush()
            self?.scene?.board.flushPendingEdits()
        }
        let handle: @MainActor @Sendable (Data) -> Data? = { line in
            AgentProtocol.reply(to: line, call: tools.call)
        }
        agents = AgentSocket(handle: handle)
        web = AgentHTTP(handle: handle)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Telemetry.flush()
        // Quit from the onboarding: the practice board must not overwrite the
        // real window's state.
        guard onboarding == nil else { return }
        agents?.stop()
        web?.stop()
        // The windows that stand open come back at the next launch (owner
        // 2026-12-15).
        var open: [String] = []
        if settingsWindow?.window.isVisible == true { open.append("settings") }
        if timeLogWindow.isOpen { open.append("timeLog") }
        open.append(contentsOf: (noteWindows?.openTaskIds ?? []).map { "note-" + $0 })
        UserDefaults.standard.set(open, forKey: "openWindowsAtQuit")
        // Quitting to get out of the block costs the run.
        if blocker?.active == true { dispatchTimer(.timerStop) }
        noteWindows?.flush()
        scene?.pane.flush()
        flushTimer?.invalidate()
        scene?.board.flushPendingEdits()
        // Quitting: no deleted task or note outlives the session on disk
        // (owner 2026-12-18); the undo stack dies here anyway.
        try? core?.shutdown()
        scene?.persistPaneState()
    }

    // MARK: - Timer (phase 4c)

    /// Wires the tick engine, the header buttons, the status bar item, the
    /// chevron menu, the notifications and the settings window.
    private func setUpTimer(core: Core, store: BoardStore, scene: MainWindowFactory.Scene) {
        let engine = TimerEngine(core: core)
        self.engine = engine
        engine.onStateChanged = { [weak self] state in
            self?.timerStateChanged(state)
        }

        let statusBar = StatusBarTimer(engine: engine)
        self.statusBar = statusBar
        statusBar.onOpenWindow = { [weak self] in self?.showMainWindow() }
        statusBar.onStart = { [weak self] mode in
            self?.dispatchRunningTimer(mode == .stopwatch ? .timerStopwatch : .timerStartPause)
        }
        statusBar.onSettings = { [weak self] in
            self?.showMainWindow()
            self?.showSettingsAction(nil)
        }
        statusBar.onTaskDone = { [weak self] id in
            guard let self else { return }
            scene.board.flushPendingEdits()
            _ = try? store.dispatch([.setDone(id: id, done: true)])
            engine.refresh(force: true)
        }
        statusBar.onOpen = { [weak self] in self?.refreshStatusTasks() }
        statusBar.onUndo = { [weak self] redo in
            guard let self else { return }
            scene.board.performUndo(redo: redo)
            engine.refresh(force: true)
        }
        statusBar.onPauseResume = { [weak self] in self?.dispatchRunningTimer(.timerStartPause) }
        statusBar.onStop = { [weak self] in self?.dispatchRunningTimer(.timerStop) }
        statusBar.onSkip = { [weak self] in self?.dispatchRunningTimer(.timerSkip) }
        statusBar.onTaskTap = { [weak self] taskId in self?.focusTask(taskId) }

        notifications.registerCategories()
        listener.onPhaseFinished = { [weak self] phase, next in
            self?.notifications.phaseFinished(phase: phase, next: next)
            Telemetry.send("Timer.phaseFinished", ["phase": "\(phase)"])
        }
        notifications.onStartPhase = { [weak self] target in
            self?.startPhaseIfPaused(target)
        }
        notifications.onSkip = { [weak self] in self?.dispatchTimer(.timerSkip) }
        notifications.onOpenWindow = { [weak self] in self?.showMainWindow() }
        notifications.onBlocked = { [weak scene] in
            scene?.board.toasts.add(
                Toast(
                    id: "notifications-off",
                    title: L10n.Notif.off,
                    description: L10n.Notif.offHint,
                    actions: [.init(label: L10n.Notif.turnOn) { _ in PomodoroNotifications.openSystemSettings() }],
                    orientation: .vertical
                ))
        }

        // The header buttons (owner phase 4c): ▶ starts the stopwatch or
        // pauses/resumes; 🍅 starts or pauses the pomodoro; the chevron
        // opens the durations menu.
        scene.board.onPlay = { [weak self] in
            self?.dispatchTimer(playButtonCommand(self?.engine?.lastState))
        }
        // Phase 4d (owner 2026-12-12): while the pomodoro runs, its own
        // button cancels it (stop → Idle, outcome Abandoned) instead of
        // pausing — the pause of the running phase belongs to ▶.
        scene.board.onPomodoro = { [weak self] in
            self?.dispatchTimer(pomodoroButtonCommand(self?.engine?.lastState))
        }
        scene.board.onStop = { [weak self] in self?.dispatchTimer(.timerStop) }
        scene.board.onSkip = { [weak self] in self?.dispatchTimer(.timerSkip) }
        engine.onClock = { [weak self] in
            self?.scene?.board.updateTimerState($0)
            self?.showSpacePlate()
        }
        scene.board.onPomodoroMenu = { [weak self] in self?.showDurationsPopover() }
        // The search is the filter (v1 SetFilter): every keystroke narrows
        // the board, an empty field shows everything again.

        let blocker = Blocker(core: core)
        blocker.onGiveUp = { [weak self] in self?.dispatchTimer(.timerStop) }
        blocker.follow(core.loadedTimerState())
        self.blocker = blocker

        settingsWindow = SettingsWindow()
        settingsWindow?.onTimerSettings = { [weak self] settings in
            self?.dispatchTimer(.setTimerSettings(settings: settings))
        }
        settingsWindow?.onAutoMoveDone = { [weak self] enabled in
            self?.dispatchTimer(.setAutoMoveDone(enabled: enabled))
        }
        settingsWindow?.onWorkingColumn = { [weak self] column in
            self?.dispatchTimer(.setWorkingColumn(column: column))
        }
        settingsWindow?.model.onSpaceAccent = { [weak self] in
            guard let store = self?.store else { return }
            SpaceAccent.apply(store.spaces, current: store.currentSpace)
            // The switch mirrors the store's value; without this it keeps the
            // colour from before the flip until the next space change.
            store.refreshAccent()
            self?.syncSettingsAccent()
        }
        settingsWindow?.onCheckUpdates = { [weak self] in
            self?.checkForUpdatesAction(nil)
        }

        engine.start()

        // Dev aid (v1 `YATT_PICKER`): open the durations popover on its own
        // for hover tests.
        if ProcessInfo.processInfo.environment["YATT_PICKER"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showDurationsPopover()
            }
        }

        // Dev aid: open the app's own update panel without a menu click
        // (acceptance tests and screen recordings). A manual check is
        // user-initiated, so the panel shows its result at once.
        if ProcessInfo.processInfo.environment["YATT_CHECK_UPDATES_ON_LAUNCH"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.checkForUpdatesAction(nil)
            }
        }

        // Dev aid: open the settings window on its own, as the menu does,
        // for screenshots and tests of a page without a click.
        if ProcessInfo.processInfo.environment["YATT_SETTINGS_ON_LAUNCH"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showSettingsAction(nil)
            }
        }

        // Dev aid: the «Что нового» layer over the settings, for screenshots
        // of the release list without a click through the pages.
        if ProcessInfo.processInfo.environment["YATT_RELEASE_HISTORY"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.settingsWindow?.showReleaseHistory()
            }
        }
    }

    /// The status item's commands act on the timer it shows.
    private func dispatchRunningTimer(_ command: Command) {
        scene?.board.flushPendingEdits()
        store?.showRunningSpace()
        dispatchTimer(command)
    }

    /// Publishes a timer state to the header and the status bar. The state
    /// change is also the moment to ask for the notification permission
    /// (owner phase 4c: at the first timer run).
    private func timerStateChanged(_ state: TimerState) {
        scene?.pane.refreshProps()
        noteWindows?.refreshProps()
        scene?.board.updateTimerState(state)
        showRunningSpaceTime()
        followPomodoro(core?.loadedTimerState() ?? state)
        blocker?.follow(core?.loadedTimerState() ?? state)
        if state.isRunning {
            notifications.requestAuthorizationIfNeeded()
        }
        let loaded = core?.loadedTimerState() ?? state
        refreshStatusTasks()
    }

    /// The status panel's column and task rows, as the board has them now: a
    /// tick or an edit there changes no timer state.
    private func refreshStatusTasks() {
        guard let core, let store else { return }
        let state = core.loadedTimerState()
        statusBar?.show(column: store.trackedColumn.presentation)
        statusBar?.update(state: state, tasks: statusTasks(state: state))
    }

    /// The time on the tab of another space whose timer runs.
    private func showSpacePlate() {
        guard let core else { return }
        let state = core.loadedTimerState()
        scene?.board.spaceTabs.timer(PlateTimer(state), on: core.runningSpace() ?? store?.currentSpace)
    }

    private func showRunningSpaceTime() {
        showSpacePlate()
        guard let store, let core, let running = core.runningSpace(), running != store.currentSpace else {
            scene?.board.spaceTabs.note(nil, on: nil)
            return
        }
        scene?.board.spaceTabs.note(TimerLook(core.loadedTimerState()).label, on: running)
    }

    /// The status menu's task rows: the tracked tasks of the working column
    /// with their time; when nothing is tracked, all of the column's
    /// top-level tasks (v1 rule).
    private func statusTasks(state: TimerState) -> [StatusBarTimer.TaskRow] {
        guard let store else { return [] }
        let top = store.core.snapshot(column: store.trackedColumn).filter { $0.parent == nil }
        let active = Set(state.activeTaskIds)
        let rows = top.filter { active.contains($0.taskId) }
        let chosen = (rows.isEmpty ? top : rows).filter { !$0.done }
        return chosen.map {
            StatusBarTimer.TaskRow(
                id: $0.id,
                taskId: $0.taskId,
                title: $0.title,
                totalMs: store.taskTime(taskId: $0.taskId)
            )
        }
    }

    /// One timer command through the store, then an immediate engine
    /// refresh so the header and the status bar react at once.
    private func dispatchTimer(_ command: Command) {
        guard let store else { return }
        do {
            try store.dispatch([command])
        } catch {
            NSSound.beep()
        }
        engine?.refresh(force: true)
    }

    /// The notification's «Начать перерыв» / «Начать работу» (owner fix
    /// 2026-12-12): starts the announced phase only if it is not running —
    /// never pauses.
    private func startPhaseIfPaused(_ target: Phase) {
        guard let engine, let current = engine.lastState,
              let command = phaseStartCommand(current: current, target: target)
        else { return }
        dispatchTimer(command)
    }

    private func applyTimerSettings(_ change: (inout TimerSettings) -> Void) {
        guard let store else { return }
        var settings = store.settings.timer
        change(&settings)
        dispatchTimer(.setTimerSettings(settings: settings))
    }

    /// Opens (or closes) the v1 durations popover under the 🍅 pill. The
    /// picker carries only the two drums and «Настройки помидора…» — as in
    /// v1, the long-break rules live in the settings.
    private func showDurationsPopover() {
        guard let store, let scene else { return }
        if durationsPopover == nil {
            let picker = DurationPicker(
                workMinutes: store.settings.timer.workSecs / 60,
                breakMinutes: store.settings.timer.shortBreakSecs / 60
            )
            picker.onDurations = { [weak self] work, breakMin in
                self?.applyTimerSettings {
                    $0.workSecs = work * 60
                    $0.shortBreakSecs = breakMin * 60
                }
            }
            picker.onOpenSettings = { [weak self] in self?.showSettings() }
            let menu = GlassMenu(
                content: picker.root,
                width: DurationPicker.width,
                height: DurationPicker.height
            )
            menu.onToggle = { [weak self] in self?.scene?.board.setDurationsMenu(open: $0) }
            durationsPopover = (menu, picker)
        }
        durationsPopover?.menu.toggle(anchor: scene.board.pomodoroAnchorView ?? scene.board)
    }

    @objc func showSettingsAction(_ sender: Any?) {
        showSettings()
    }

    func showSettings() {
        guard let store else { return }
        settingsWindow?.show(
            settings: store.settings.timer,
            // The open space's own counted column: the general setting may
            // name a column of another space.
            workingColumn: store.spaces.first { $0.id == store.currentSpace }?.tracked ?? store.settings.workingColumn,
            autoMoveDone: store.settings.autoMoveDone,
            locked: scene?.board.inPomodoro ?? false
        )
        settingsWindow?.syncAccents(store: store)
    }

    /// The accents the settings window shows, from the store's one value
    /// (owner 2026-12-16): the effective one and the space's own colour.
    private func syncSettingsAccent() {
        guard let store else { return }
        settingsWindow?.syncAccents(store: store)
    }

    func showMainWindow() {
        if let onboarding { return onboarding.showWindow() }
        NSApp.activate(ignoringOtherApps: true)
        scene?.window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Updates

    /// The settings button and the app menu both come here.
    @objc func checkForUpdatesAction(_ sender: Any?) {
        guard let updater else {
            return
        }
        // Sparkle refuses a second check while one runs; asking shows the
        // panel in focus instead (UpdateDriver.showUpdateInFocus).
        updater.checkForUpdates()
    }

    /// The window the update plate lies over: the one in use if it is ours,
    /// otherwise any visible one. `nil` with every window closed.
    private func panelHost() -> NSWindow? {
        let own = [settingsWindow?.window, scene?.window].compactMap { $0 }
        if let key = NSApp.keyWindow, own.contains(where: { $0 === key }) {
            return key
        }
        return own.first { $0.isVisible }
    }

    /// The status menu row click: open the window and focus the task by
    /// TaskId (owner phase 4c).
    let palette = CommandPalette()

    /// A task picked in ⌘P: its space, its column, its page in the pane.
    func paletteOpen(_ taskId: String, space: String, column: ColumnId) {
        guard let scene, let store else { return }
        // The library lies over the board and would hide the task.
        scene.closeArchive()
        scene.board.selectSpace(space)
        if FocusMode.isOn {
            noteWindows?.show(taskId)
            return
        }
        scene.board.focusTask(taskId: taskId, in: column)
        paneTaskId = taskId
        refreshPane()
        scene.showInspector()
    }

    /// The caret on the «new task» line.
    func paletteNewTask() {
        showMainWindow()
        scene?.closeArchive()
        scene?.board.focusNewTask()
    }

    /// The task the pane shows (a `TaskRow.id`); `nil` until one is opened.
    var paneTaskId: String? { didSet { markOpenTask() } }
    private var paneShut: NSKeyValueObservation?

    /// The board outlines the task whose note the open sidebar shows.
    private func markOpenTask() {
        let shut = scene?.inspectorItem.isCollapsed ?? true
        ColumnTextView.openTaskId = shut ? nil : paneTaskId
    }

    /// Fills the pane from the live snapshots. A task that is gone (deleted,
    /// undone) leaves the pane empty.
    func refreshPane() {
        guard let scene, let store, let taskId = paneTaskId else { return }
        for column in ColumnId.all {
            if store.snapshot(column).contains(where: { $0.taskId == taskId }) {
                scene.pane.show(taskId: taskId, column: column, store: store)
                return
            }
        }
        scene.pane.show(taskId: nil, column: .backlog, store: nil)
    }

    private func focusTask(_ taskId: String) {
        guard let scene else { return }
        showMainWindow()
        if let column = scene.board.columnContaining(taskId: taskId) {
            scene.board.focusTask(taskId: taskId, in: column)
        }
    }

    /// Phase 3b: the «Переносить выполненные в „Готово“» checkbox. The item
    /// target is `self` (no editor needed), so validation syncs the checkmark
    /// with the setting on every menu open.
    @objc func toggleAutoMoveDone(_ sender: NSMenuItem) {
        guard let store else { return }
        let enabled = !store.autoMoveDone
        do {
            try store.dispatch([.setAutoMoveDone(enabled: enabled)])
        } catch {
            NSSound.beep()
        }
    }

    /// Debounced persistence: one write 300 ms after the last change.
    private func scheduleFlush() {
        flushTimer?.invalidate()
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                try? self?.core?.flush()
            }
        }
    }

    // MARK: - Menu

    /// Minimal native menu: the app menu (Quit) and View → «Панель задачи»
    /// (⌘⌥I), which `NSSplitViewController` handles through the responder chain.
    private func installMainMenu() {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        NSApp.windowsMenu = menu.items.last?.submenu
    }

    /// Separate from installing it, so that the help list can be checked
    /// against the real menu.
    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: L10n.Menu.about,
            action: #selector(showAbout),
            keyEquivalent: ""
        ).target = self
        // Sparkle's check, routed through the delegate: the app menu is built
        // in code and has no responder-chain route to the updater.
        let updatesItem = NSMenuItem(
            title: L10n.Menu.checkUpdates,
            action: #selector(checkForUpdatesAction(_:)),
            keyEquivalent: ""
        )
        updatesItem.target = self
        appMenu.addItem(updatesItem)
        appMenu.addItem(.separator())
        // Phase 4c: the settings window (the pomodoro tab). The target is
        // the delegate — the app menu item has no responder-chain route.
        let settingsItem = NSMenuItem(
            title: L10n.Menu.settings,
            action: #selector(showSettingsAction(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        let onboardingItem = NSMenuItem(
            title: L10n.text("onb-menu"), action: #selector(showOnboardingAgain(_:)), keyEquivalent: ""
        )
        onboardingItem.target = self
        appMenu.addItem(onboardingItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.Menu.quit,
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appItem.submenu = appMenu

        // Phase 4d (owner 2026-12-12): app-wide undo/redo in the single Rust
        // history stack. The items target the delegate — `NSWindow` answers
        // `undo:` in the responder chain and would swallow a target-less
        // route before it reached the app delegate.
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: L10n.Menu.edit)
        let undoItem = NSMenuItem(
            title: L10n.Menu.undo,
            action: #selector(undoAction(_:)),
            keyEquivalent: "z"
        )
        undoItem.target = self
        editMenu.addItem(undoItem)
        let redoItem = NSMenuItem(
            title: L10n.Menu.redo,
            action: #selector(redoAction(_:)),
            keyEquivalent: "z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        redoItem.target = self
        editMenu.addItem(redoItem)
        // The standard text commands go down the responder chain (target nil):
        // without them ⌘X/⌘C/⌘V/⌘A never reach the column editor or the
        // search field, and a pasted image could not reach `paste(_:)`.
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.Menu.cut, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.Menu.copyItem, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.Menu.paste, action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.Menu.selectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: L10n.Menu.view)
        let inspector = NSMenuItem(
            title: L10n.Menu.taskPanel,
            action: #selector(NSSplitViewController.toggleInspector(_:)),
            keyEquivalent: "i"
        )
        inspector.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(inspector)
        let sidebar = NSMenuItem(
            title: L10n.Sidebar.title, action: #selector(toggleSidebarAction(_:)), keyEquivalent: "s"
        )
        sidebar.keyEquivalentModifierMask = [.command, .control]
        sidebar.target = self
        viewMenu.addItem(sidebar)
        let archive = NSMenuItem(
            title: L10n.Sidebar.archive, action: #selector(toggleArchiveAction(_:)), keyEquivalent: "a"
        )
        archive.keyEquivalentModifierMask = [.command, .shift]
        archive.target = self
        viewMenu.addItem(archive)
        let find = NSMenuItem(title: L10n.text("menu-palette"), action: #selector(showPalette(_:)), keyEquivalent: "p")
        find.target = self
        viewMenu.addItem(find)
        // The old search's key opens the palette too.
        let findAlias = NSMenuItem(title: L10n.text("menu-palette"), action: #selector(showPalette(_:)), keyEquivalent: "f")
        findAlias.target = self
        findAlias.isHidden = true
        findAlias.allowsKeyEquivalentWhenHidden = true
        viewMenu.addItem(findAlias)
        let full = NSMenuItem(
            title: L10n.Menu.fullscreen, action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"
        )
        full.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(full)
        if AppVersion.isDevBuild {
            let head = NSMenuItem(title: "Шапка доски и архива (dev)…", action: #selector(showHeadTuning(_:)), keyEquivalent: "")
            head.target = self
            viewMenu.addItem(head)
        }
        viewItem.submenu = viewMenu

        // Phase 3b: the native «Задача» menu. Task items target nil — the
        // responder chain delivers them to the focused column editor; the
        // settings checkbox targets this delegate. `validateMenuItem` in the
        // editor (and here for the checkbox) disables what cannot run.
        let taskItem = NSMenuItem()
        mainMenu.addItem(taskItem)
        let taskMenu = NSMenu(title: L10n.Menu.task)
        for item in TaskMenu.makeTaskItems(target: nil) {
            taskMenu.addItem(item)
        }
        taskMenu.addItem(NSMenuItem(
            title: L10n.Menu.duplicate, action: #selector(ColumnTextView.menuDuplicate(_:)), keyEquivalent: "d"
        ))
        taskMenu.addItem(.separator())
        let log = NSMenuItem(title: L10n.Menu.timeLog, action: #selector(showTimeLog(_:)), keyEquivalent: "l")
        log.target = self
        taskMenu.addItem(log)
        taskMenu.addItem(.separator())
        taskMenu.addItem(TaskMenu.makeSettingsItem(target: self))
        taskItem.submenu = taskMenu

        // The window's own commands; as `windowsMenu` it also gets the
        // system's moving and tiling ones.
        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: L10n.Menu.window)
        windowMenu.addItem(
            withTitle: L10n.Menu.minimize, action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
        )
        windowMenu.addItem(withTitle: L10n.Menu.zoom, action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: L10n.Menu.close, action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu

        // The system's Help menu, with its search and its shortcut.
        let helpItem = NSMenuItem()
        mainMenu.addItem(helpItem)
        let helpMenu = NSMenu(title: L10n.Chrome.help)
        let keys = NSMenuItem(title: L10n.HelpSheet.title, action: #selector(showHelpAction(_:)), keyEquivalent: "")
        keys.target = self
        helpMenu.addItem(keys)
        helpItem.submenu = helpMenu
        NSApp.helpMenu = helpMenu

        HelpSheetController.markOwn(mainMenu)
        return mainMenu
    }

    /// TEMPORARY, dev builds only (`HeadTuning`).
    @objc func showHeadTuning(_ sender: Any?) {
        guard let scene else { return NSSound.beep() }
        showMainWindow()
        HeadTuningPanel.shared.show(over: scene.window) { [weak scene] in
            guard let scene, !FocusMode.isOn else { return NSSound.beep() }
            if scene.board.library == nil { scene.showArchivePage() } else { scene.closeArchive() }
        }
    }

    @objc func toggleSidebarAction(_ sender: Any?) {
        guard !FocusMode.isOn, let scene else { return NSSound.beep() }
        showMainWindow()
        scene.toggleSidebar()
    }

    @objc func toggleArchiveAction(_ sender: Any?) {
        guard !FocusMode.isOn, let scene else { return NSSound.beep() }
        // Before the main window takes the keys and shuts it by itself.
        if scene.archivePopup != nil { return scene.closeArchive() }
        showMainWindow()
        scene.toggleArchive()
    }

    @objc func showHelpAction(_ sender: Any?) {
        showMainWindow()
        scene?.showHelp()
    }

    @objc func showTimeLog(_ sender: Any?) {
        guard let store, let dataURL else { return }
        timeLogWindow.show(store: store, dataDir: dataURL)
    }

    private func setFocusMode(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: FocusMode.key)
        applyFocusMode()
    }

    /// The window shrinks to the one column; turned off, it takes its old
    /// frame back.
    private func applyFocusMode() {
        guard let scene else { return }
        scene.board.applyFocusMode()
        scene.followFocusMode()
        let window = scene.window
        let defaults = UserDefaults.standard
        if FocusMode.isOn {
            scene.inspectorItem.isCollapsed = true
            window.minSize = FocusMode.windowSize
            guard defaults.string(forKey: FocusMode.frameKey) == nil else { return }
            defaults.set(NSStringFromRect(window.frame), forKey: FocusMode.frameKey)
            let size = NSSize(width: 380, height: 560)
            window.setFrame(NSRect(
                origin: NSPoint(x: window.frame.minX, y: window.frame.maxY - size.height), size: size
            ), display: true, animate: true)
        } else {
            if let saved = defaults.string(forKey: FocusMode.frameKey) {
                window.setFrame(NSRectFromString(saved), display: true, animate: true)
                defaults.removeObject(forKey: FocusMode.frameKey)
            }
            window.minSize = NSSize(width: Layout.windowMinWidth, height: Layout.windowMinHeight)
        }
    }

    private var wasWorking = false

    /// A pomodoro's work turns the focus on, its end turns it off.
    private func followPomodoro(_ state: TimerState) {
        let working = state.mode == .pomodoro && state.phase == .work && state.isRunning
        guard working != wasWorking else { return }
        wasWorking = working
        if UserDefaults.standard.bool(forKey: FocusMode.autoKey) { setFocusMode(working) }
    }

    // MARK: - App-wide undo/redo (phase 4d)

    @objc func undoAction(_ sender: Any?) { performUndo(redo: false) }

    @objc func redoAction(_ sender: Any?) { performUndo(redo: true) }

    /// A note window has a focus of its own; the board's knows nothing of it.
    private func performUndo(redo: Bool) {
        // Words still waiting in a note are saved first, so undo reverts them.
        noteWindows?.flush()
        if noteWindows?.performUndo(redo: redo) != true { scene?.board.performUndo(redo: redo) }
    }

    /// Keep the settings checkmark in sync every time the menu opens, and
    /// gate undo/redo by the Rust history stack.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleAutoMoveDone(_:)):
            menuItem.state = store?.autoMoveDone == true ? .on : .off
            return true
        case #selector(undoAction(_:)):
            return store?.core.canUndo() ?? false
        case #selector(redoAction(_:)):
            return store?.core.canRedo() ?? false
        default:
            // Delegate-targeted items without special state (Настройки…,
            // pomodoro settings) stay enabled.
            return true
        }
    }
}

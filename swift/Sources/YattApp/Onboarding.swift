import AppKit
import UserNotifications
import YattFFIBindings
import YattUI

/// First-run onboarding (owner 2026-12-19): the permissions window, then a
/// practice board on a throwaway data folder, popovers that lead by the hand,
/// and «а ещё можно так». The real tasks are not even opened while it runs.
/// DESIGN-TODO: none of it is in the mock.
@MainActor
final class Onboarding: NSObject, NSWindowDelegate {
    enum Mode: Equatable {
        /// The first launch ever.
        case first
        /// «Показать онбординг» from the menu.
        case replay
        /// `--onboarding`: from the start, permissions are play ones.
        case fake
    }

    static let doneKey = "cherry.onboarding.done"
    static let stepKey = "cherry.onboarding.step"
    static let tipKey = "cherry.onboarding.boardTip"

    /// Which onboarding this launch asks for; `nil` for the usual start. A
    /// user with data never sees it by itself.
    static func mode(arguments: [String], dataDir: String, defaults: UserDefaults) -> Mode? {
        if arguments.contains("--onboarding") { return .fake }
        if arguments.contains("--onboarding-replay") { return .replay }
        guard !defaults.bool(forKey: doneKey) else { return nil }
        let data = (try? FileManager.default.contentsOfDirectory(atPath: dataDir)) ?? []
        return data.allSatisfy { $0.hasPrefix(".") } ? .first : nil
    }

    enum Step: Int, CaseIterable {
        case write, subtask, drag, play, check
        var name: String { "\(self)" }
    }

    private let mode: Mode
    private let finished: (_ skipped: Bool) -> Void

    private var permissions: PermissionsWindow?
    private(set) var scene: MainWindowFactory.Scene?
    var onScene: ((MainWindowFactory.Scene) -> Void)?
    private(set) var store: BoardStore?
    private var engine: TimerEngine?
    private var durations: (menu: GlassMenu, picker: DurationPicker)?
    private let listener = CoreListenerBridge()
    private var folder: URL?

    private(set) var step = Step.write
    private var done = false
    /// The board as each step found it: «назад» returns there.
    private var marks: [Step: [[TaskRow]]] = [:]
    private var touched = false
    private var lastSignature: [String] = []
    private var ticker: Timer?
    private var advancing = false
    private var seedRows = 0
    private var seedIDs: Set<String> = []
    /// Typing: when the last key went down, and whether ↩ has ended the task.
    private var lastKey = Date.distantPast
    private var returned = false
    private var keys: Any?
    /// The card in hand, in the window's space.
    private var carried: NSRect?
    /// Where the popover is headed.
    private var anchor = NSRect.zero

    private let popover = NSPopover()
    private let tipTitle = NSTextField(labelWithString: "")
    private let tipText = NSTextField(wrappingLabelWithString: "")
    private let source = HighlightView()
    private let target = HighlightView()
    private let arrow = ArrowView()
    private var skip = GlassButton(frame: .zero, glyphs: [])
    /// Back and forward in one glass: a circle while there is one of them,
    /// a capsule when both (owner 2026-12-20, frame by frame after Radian).
    private let steps = GlassIsland()
    /// The room the finish button takes beside «back».
    private var footerExtra: CGFloat = 0
    private let back = CapsuleButton()
    private let next = CapsuleButton()
    private(set) var more: NSView?

    init(mode: Mode, finished: @escaping (_ skipped: Bool) -> Void) {
        self.mode = mode
        self.finished = finished
    }

    func start() {
        event("Onboarding.started", ["mode": "\(mode)"])
        let window = PermissionsWindow(fake: mode == .fake) { [weak self] kind, result in
            self?.event("Onboarding.permission", ["kind": kind, "result": result])
        }
        window.onContinue = { [weak self] in
            self?.permissions?.window.orderOut(nil)
            self?.permissions = nil
            self?.openPractice()
        }
        permissions = window
        window.show()
    }

    func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        (permissions?.window ?? scene?.window)?.makeKeyAndOrderFront(nil)
    }

    private func event(_ name: String, _ extra: [String: String] = [:]) {
        // Trying it out under the flag counts for nothing.
        guard mode != .fake else { return NSLog("Cherry: %@ %@", name, extra.description) }
        Telemetry.send(name, extra)
    }

    // MARK: - Practice board

    func openPractice() {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("YattPractice-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        Telemetry.practice = true
        let core: Core
        do { core = try Core.open(dataDir: folder.path, listener: listener) } catch {
            NSLog("Cherry: practice board did not open — %@", "\(error)")
            return finish(skipped: true)
        }
        let store = BoardStore(core: core, listener: listener)
        self.store = store
        listener.onColumnsChanged = { [weak store] in store?.reload(columns: $0) }
        seed(store)

        let scene = MainWindowFactory.make(store: store, collapsed: true, autosave: false)
        // Where the real window stands: the board takes over in place.
        scene.window.center()
        scene.window.setFrameUsingName("Main")
        self.scene = scene
        onScene?(scene)
        let engine = TimerEngine(core: core)
        self.engine = engine
        engine.onStateChanged = { [weak scene] in scene?.board.updateTimerState($0) }
        engine.onClock = { [weak scene] in scene?.board.updateTimerState($0) }
        scene.board.onPlay = { [weak self] in
            self?.run(playButtonCommand(self?.engine?.lastState))
        }
        scene.board.onPomodoro = { [weak self] in
            self?.run(pomodoroButtonCommand(self?.engine?.lastState))
        }
        scene.board.onStop = { [weak self] in self?.run(.timerStop) }
        scene.board.onSkip = { [weak self] in self?.run(.timerSkip) }
        scene.board.onPomodoroMenu = { [weak self] in self?.showDurations() }
        engine.start()
        scene.window.delegate = self
        scene.window.makeKeyAndOrderFront(nil)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastKey = Date()
                if event.keyCode == 36, self.satisfied(.write) { self.returned = true }
            }
            return event
        }
        TaskDrag.onCarry = { [weak self] card in
            self?.carried = card
            self?.place()
        }
        buildControls(in: scene.board)

        // A run cut short goes on from the same step.
        let saved = mode == .first ? UserDefaults.standard.integer(forKey: Self.stepKey) : 0
        lastSignature = signature()
        marks[.write] = board()
        for _ in 0 ..< min(saved, Step.allCases.count - 1) {
            perform(step)
            enter(Step(rawValue: step.rawValue + 1) ?? .check)
        }
        show()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func seed(_ store: BoardStore) {
        guard let backlog = ColumnId.all.first else { return }
        for title in [L10n.text("onb-sample-2"), L10n.text("onb-sample-1")] {
            _ = try? store.dispatch([.create(column: backlog, after: nil, parent: nil, title: title)])
        }
        seedRows = 2
        seedIDs = Set(rows(backlog).map(\.taskId))
    }

    private func run(_ command: Command) {
        _ = try? store?.dispatch([command])
        engine?.refresh(force: true)
    }

    /// The chevron's menu, on the practice board's own settings.
    private func showDurations() {
        guard let store, let scene else { return }
        if durations == nil {
            let picker = DurationPicker(
                workMinutes: store.settings.timer.workSecs / 60,
                breakMinutes: store.settings.timer.shortBreakSecs / 60
            )
            picker.onDurations = { [weak self] work, pause in
                guard let self, var settings = self.store?.settings.timer else { return }
                settings.workSecs = work * 60
                settings.shortBreakSecs = pause * 60
                self.run(.setTimerSettings(settings: settings))
            }
            // The full settings are not part of the tour.
            picker.onOpenSettings = { [weak self] in self?.durations?.menu.close() }
            let menu = GlassMenu(content: picker.root, width: DurationPicker.width, height: DurationPicker.height)
            menu.onToggle = { [weak scene] in scene?.board.setDurationsMenu(open: $0) }
            durations = (menu, picker)
        }
        durations?.menu.toggle(anchor: scene.board.pomodoroAnchorView ?? scene.board)
    }

    private var backlog: ColumnId? { ColumnId.all.first }
    private var working: ColumnId? { store?.trackedColumn }
    private var doneColumn: ColumnId? { store?.columns.first { $0.done }?.id }

    private func rows(_ column: ColumnId?) -> [TaskRow] {
        guard let store, let column else { return [] }
        return store.snapshot(column)
    }

    private func board() -> [[TaskRow]] { ColumnId.all.map { rows($0) } }

    private func restore(_ mark: [[TaskRow]]) {
        for column in ColumnId.all {
            // A parent takes its subtasks with it: one root at a time.
            while let row = rows(column).first(where: { $0.parent == nil }) {
                let before = rows(column).count
                run(.delete(ids: [row.id]))
                if rows(column).count == before { break }
            }
        }
        for (column, saved) in zip(ColumnId.all, mark) {
            /// Old section id to the new one, and the last child of each parent.
            var made: [String: String] = [:]
            var last: [String?: String] = [:]
            for row in saved {
                let parent = row.parent.flatMap { made[$0] }
                let known = Set(rows(column).map(\.id))
                run(.create(column: column, after: last[parent], parent: parent, title: row.title))
                guard let new = rows(column).first(where: { !known.contains($0.id) }) else { continue }
                made[row.id] = new.id
                last[parent] = new.id
                if row.done { run(.setDone(id: new.id, done: true)) }
            }
        }
    }

    private func signature() -> [String] {
        ColumnId.all.enumerated().flatMap { index, column in
            rows(column).map { "\(index)|\($0.taskId)|\($0.title)|\($0.depth)|\($0.done)" }
        }
    }

    // MARK: - Steps

    private func satisfied(_ step: Step) -> Bool {
        switch step {
        case .write: ColumnId.all.flatMap { rows($0) }.filter { !$0.title.isEmpty }.count > seedRows
        case .subtask: ColumnId.all.contains { rows($0).contains { $0.depth > 0 } }
        case .drag: rows(working).contains { !$0.done }
        case .play: engine?.lastState?.isRunning == true
        case .check: ColumnId.all.contains { rows($0).contains { $0.done } }
        }
    }

    /// The step done for the user («вперёд», and resuming).
    private func perform(_ step: Step) {
        guard !satisfied(step) else { return }
        scene?.board.flushPendingEdits()
        switch step {
        case .write:
            if let backlog {
                run(.create(column: backlog, after: rows(backlog).last?.id, parent: nil, title: L10n.text("onb-sample-3")))
            }
        case .subtask:
            if let row = rows(backlog).dropFirst().last(where: { $0.depth == 0 }) { run(.indent(id: row.id)) }
        case .drag:
            if let working, let row = rows(backlog).first(where: { $0.parent == nil }) {
                run(.move(ids: [row.id], to: working, after: nil))
            }
        case .play:
            run(.timerStartPause)
        case .check:
            if let row = rows(working).last(where: { !$0.done }) { run(.setDone(id: row.id, done: true)) }
        }
    }

    private func enter(_ next: Step) {
        step = next
        returned = false
        marks[next] = board()
        lastSignature = signature()
        if mode == .first { UserDefaults.standard.set(next.rawValue, forKey: Self.stepKey) }
    }

    private func advance(how: String) {
        event("Onboarding.step", ["step": step.name, "how": how])
        guard let following = Step(rawValue: step.rawValue + 1) else { return showMore() }
        enter(following)
        show()
    }

    @objc func goNext() {
        guard more == nil else { return }
        perform(step)
        advance(how: "next")
    }

    @objc func goBack() {
        // From the last screen back is the last step again.
        let fromMore = more != nil
        if fromMore {
            more?.removeFromSuperview()
            more = nil
            footerExtra = 0
            done = false
            skip.isHidden = false
        }
        guard let previous = Step(rawValue: step.rawValue - (fromMore ? 0 : 1)) else { return }
        event("Onboarding.back", ["step": step.name])
        scene?.board.flushPendingEdits()
        if engine?.lastState?.isRunning == true, previous.rawValue <= Step.play.rawValue { run(.timerStop) }
        // Laid anew, not undone: the core's undo of a move made under a
        // running timer leaves the task in both columns.
        if let mark = marks[previous] { restore(mark) }
        step = previous
        lastSignature = signature()
        if mode == .first { UserDefaults.standard.set(previous.rawValue, forKey: Self.stepKey) }
        show()
    }

    private func tick() {
        guard !done else { return }
        let now = signature()
        if now != lastSignature {
            if !advancing { touched = true }
            lastSignature = now
        }
        place()
        guard !advancing else { return }
        // Mid-word is not done: ↩ ends the task, or a long enough pause.
        let typing = step == .write && !returned && Date().timeIntervalSince(lastKey) < 3
        guard satisfied(step) else { return say(step.name) }
        guard !typing else { return say("typing") }
        advancing = true
        say("done")
        source.done = true
        let at = step
        // A beat to see what has just happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.advancing = false
                self.source.done = false
                if !self.done, self.step == at, self.satisfied(at) { self.advance(how: "done") }
            }
        }
    }

    // MARK: - Popover, highlights, footer

    private func buildControls(in board: BoardView) {
        tipTitle.font = .boldSystemFont(ofSize: 13)
        tipText.font = .systemFont(ofSize: 13)
        tipText.textColor = .labelColor
        tipText.preferredMaxLayoutWidth = 220
        let stack = NSStackView(views: [tipTitle, tipText])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.widthAnchor.constraint(equalToConstant: 248).isActive = true
        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .applicationDefined
        // Off: a popover still fading out counts as shown, and the next step's
        // never came.
        popover.animates = false

        let title = L10n.text("onb-skip")
        let width = ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 40
        skip = round(.text(title), width: width, label: title) { [weak self] in self?.skipAll() }
        steps.ruleless = true
        back.set(symbol: "chevron.left", title: nil, tip: L10n.text("onb-back"), size: 13)
        back.run = { [weak self] in self?.goBack() }
        next.set(symbol: "chevron.right", title: nil, tip: L10n.text("onb-next"), size: 13)
        next.run = { [weak self] in self?.goNext() }
        for view in [source, target, arrow, skip, steps] { board.addSubview(view) }
        for view in [skip, steps] { popIn(view) }
    }

    /// A footer button: the header's glass, round or a capsule.
    private func round(
        _ content: GlassButton.GlyphContent, width: CGFloat, label: String, action: @escaping () -> Void
    ) -> GlassButton {
        let frame = NSRect(x: 0, y: 0, width: width, height: TimerBar.height)
        let glyph = GlassButton.Glyph(
            content: content, size: 13, color: .labelColor,
            frame: CGRect(x: 0, y: (frame.height - 17) / 2, width: width, height: 17), weight: .medium
        )
        let button = GlassButton(frame: frame, glyphs: [glyph], action: action)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(label)
        return button
    }

    private func button(title: String?, symbol: String?, action: Selector) -> NSButton {
        let button: NSButton
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            button = NSButton(image: image, target: self, action: action)
        } else {
            button = NSButton(title: title ?? "", target: self, action: action)
        }
        button.controlSize = .large
        if #available(macOS 26.0, *) {
            button.controlSize = .extraLarge
            button.bezelStyle = .glass
            button.borderShape = .capsule
        } else {
            button.bezelStyle = .rounded
        }
        button.sizeToFit()
        if title != nil { button.frame.size.width += 16 }
        return button
    }

    /// In by blur and scale, as the timer's own buttons come.
    private func popIn(_ view: NSView) {
        view.alphaValue = 0
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated {
                guard let view else { return }
                PillMotion.pop(view, out: false)
                Glide.alpha(view, to: 1, law: PillMotion.swap)
            }
        }
    }

    // The popover stays up between steps: it travels to the next target.
    private func show() {
        source.done = false
        say(step.name)
        updateSteps()
        place()
    }

    /// Only what can be pressed stands there.
    private func updateSteps(last: Bool = false) {
        let items = (step != .write || last ? [back] : []) + (last ? [] : [next])
        for item in items { item.fixedWidth = items.count == 1 ? 28 : 32 }
        steps.items = items
        placeSteps()
    }

    private func placeSteps() {
        guard let board = scene?.board else { return }
        let height = TimerBar.height
        let width = steps.width
        let frame = NSRect(
            x: (board.safeAreaRect.midX - (width + footerExtra) / 2).rounded(),
            y: board.bounds.height - (Layout.columnFooterHeight + height) / 2, width: width, height: height
        )
        if steps.frame.width > 0, steps.frame.width != width {
            Glide.span(steps, x: frame.minX, width: width, spring: Motion.slow.bouncy1)
        } else if !Glide.isMoving(steps) {
            steps.frame = frame
        }
        steps.needsLayout = true
    }

    private func say(_ key: String) {
        let title = L10n.text("onb-\(key)-title")
        guard title != tipTitle.stringValue else { return }
        tipTitle.stringValue = title
        tipText.stringValue = L10n.text("onb-\(key)-text")
        if let view = popover.contentViewController?.view { popover.contentSize = view.fittingSize }
    }

    /// Kept up with the board: rows move as the user types and drags.
    private func place() {
        guard let board = scene?.board, let window = scene?.window, more == nil else { return }
        let height = TimerBar.height
        let y = board.bounds.height - (Layout.columnFooterHeight + height) / 2
        let pill = board.timerFrame
        // Skip on the left, the steps in the middle, all of one height.
        skip.frame = NSRect(x: 8, y: y, width: skip.frame.width, height: height)
        placeSteps()

        var from: NSRect?
        var to: NSRect?
        var radius = Layout.cardRadius
        switch step {
        case .write:
            // The line being written, once there is one; the «new» line before.
            let new = rows(backlog).first { !seedIDs.contains($0.taskId) && !$0.title.isEmpty }
            from = backlog.flatMap { board.onboardingPlate(new?.id, in: $0) }
        case .subtask:
            // Once done, the ring goes where the task went.
            from = plate(backlog, advancing
                ? rows(backlog).first { $0.depth > 0 }
                : rows(backlog).last { $0.depth == 0 && !$0.title.isEmpty })
        case .drag:
            from = advancing ? plate(working, rows(working).first) : plate(backlog, rows(backlog).first { $0.parent == nil })
            to = advancing ? nil : board.onboardingColumn(working).map {
                NSRect(x: $0.minX + 8, y: $0.minY + 8, width: $0.width - 16, height: $0.height - 8 - Layout.columnFooterHeight)
            }
        case .play:
            // A ring round the capsule is a bigger capsule.
            from = pill.insetBy(dx: -4, dy: -4)
            radius = (pill.height + 8) / 2
        case .check:
            from = advancing
                ? plate(doneColumn, rows(doneColumn).first { $0.done }) ?? plate(working, rows(working).first { $0.done })
                : plate(working, rows(working).first { !$0.done })
        }
        // In hand: the ring and the popover go with the card.
        if let carried { from = board.convert(carried, from: nil) }
        // A new thing to point at is circled anew; the same one only followed.
        let mark = "\(step.name)|\(advancing)"
        // The drag is shown by the arrow: the task is not circled, and of the
        // column only its edge is drawn (owner 2026-12-20).
        source.show(step == .drag && !advancing ? nil : from, radius: radius, key: advancing ? source.key : mark)
        target.show(
            to.map { NSRect(x: $0.minX - 14, y: $0.minY, width: 12, height: $0.height) },
            radius: 0, key: mark, divider: true
        )
        aim(from: from, to: to, on: board, key: mark)
        guard let from, window.isVisible else { return popover.close() }
        if !popover.isShown {
            anchor = from
            popover.show(relativeTo: from, of: board, preferredEdge: .maxX)
        } else if anchor != from {
            // In hand it keeps to the card; otherwise it glides over.
            let calm = carried != nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            anchor = from
            move(\.origin.x, to: from.minX, "ax", at: calm)
            move(\.origin.y, to: from.minY, "ay", at: calm)
            move(\.size.width, to: from.width, "aw", at: calm)
            move(\.size.height, to: from.height, "ah", at: calm)
        }
    }

    /// The way to drag: from under the box to the column; once in hand, from
    /// where the hand holds it (owner 2026-12-20).
    private func aim(from: NSRect?, to: NSRect?, on board: NSView, key: String) {
        guard step == .drag, let from, let to, let window = scene?.window else { return arrow.show(nil, key: "") }
        let start = carried == nil
            ? CGPoint(x: from.minX + 24, y: from.midY + 16)
            : board.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        // Under the popover, which stands level with the task: the head stays seen.
        let end = CGPoint(x: to.minX + min(to.width / 2, 150), y: max(to.minY + 64, from.midY + 110))
        arrow.frame = board.bounds
        // Over the column already: nothing left to point at.
        arrow.show(to.contains(start) ? nil : (start, end), key: key)
    }

    private func move(_ part: WritableKeyPath<NSRect, CGFloat>, to: CGFloat, _ name: String, at once: Bool) {
        let apply: (CGFloat) -> Void = { [weak self] value in
            guard let self, popover.isShown else { return }
            var rect = popover.positioningRect
            rect[keyPath: part] = value
            popover.positioningRect = rect
        }
        // In hand: a law so quick that it is at the card at once.
        Glide.value(
            popover, name, from: popover.positioningRect[keyPath: part], to: to,
            law: once ? Motion.faster.eased : Motion.slow.eased, apply: apply
        )
    }

    private func plate(_ column: ColumnId?, _ row: TaskRow?) -> NSRect? {
        guard let column, let row else { return nil }
        return scene?.board.onboardingPlate(row.id, in: column)
    }

    // MARK: - «А ещё можно так», the end

    private func showMore() {
        guard let board = scene?.board else { return finish(skipped: false) }
        done = true
        popover.close()
        source.show(nil, radius: 0, key: "")
        target.show(nil, radius: 0, key: "")
        arrow.show(nil, key: "")
        skip.isHidden = true
        updateSteps(last: true)
        // One column of one width: the icons on a line, the words on another,
        // the title and the button on its middle (owner 2026-12-20).
        let title = NSTextField(labelWithString: L10n.text("onb-more-title"))
        title.font = .systemFont(ofSize: 26, weight: .bold)
        let features = [("clock", "time"), ("hand.raised", "block"), ("sparkles", "mcp")].map { symbol, key in
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
            icon.contentTintColor = .controlAccentColor
            let head = NSTextField(labelWithString: L10n.text("onb-more-\(key)-title"))
            head.font = .systemFont(ofSize: 13, weight: .semibold)
            let text = NSTextField(wrappingLabelWithString: L10n.text("onb-more-\(key)-text"))
            text.textColor = .secondaryLabelColor
            text.preferredMaxLayoutWidth = 280
            let card = PlateView()
            for view in [icon, head, text] {
                view.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(view)
            }
            // The icon stands on the heading's line, not amid the whole card.
            NSLayoutConstraint.activate([
                card.widthAnchor.constraint(equalToConstant: 344),
                icon.centerXAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
                icon.centerYAnchor.constraint(equalTo: head.centerYAnchor),
                head.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 48),
                head.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
                text.leadingAnchor.constraint(equalTo: head.leadingAnchor),
                text.widthAnchor.constraint(equalToConstant: 280),
                text.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 2),
                text.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            ])
            return card as NSView
        }
        let list = NSStackView(views: features)
        list.orientation = .vertical
        list.spacing = 8
        let stack = NSStackView(views: [title, list])
        stack.orientation = .vertical
        stack.spacing = 40
        // The practice board stays behind, out of reach.
        let cover = CoverView(frame: board.bounds)
        cover.autoresizingMask = [.width, .height]
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
        ])
        board.addSubview(cover, positioned: .below, relativeTo: steps)
        let go = button(title: L10n.text("onb-finish"), symbol: nil, action: #selector(finishAll))
        go.font = .systemFont(ofSize: 13, weight: .medium)
        go.keyEquivalent = "\r"
        go.focusRingType = .none
        let width = (go.intrinsicContentSize.width + 16).rounded()
        footerExtra = width + 8
        placeSteps()
        go.frame = NSRect(
            x: ((board.safeAreaRect.midX - (steps.width + 8 + width) / 2).rounded()) + steps.width + 8,
            y: (Layout.columnFooterHeight - TimerBar.height) / 2, width: width, height: TimerBar.height
        )
        go.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        cover.addSubview(go)
        scene?.window.makeFirstResponder(go)
        more = cover
        popIn(cover)
    }

    @objc func skipAll() {
        event("Onboarding.skipped", ["step": step.name, "touched": "\(touched)"])
        finish(skipped: true)
    }

    @objc private func finishAll() {
        event("Onboarding.finished", ["touched": "\(touched)"])
        finish(skipped: false)
    }

    /// The practice board and its folder go away.
    private func finish(skipped: Bool) {
        done = true
        ticker?.invalidate()
        ticker = nil
        keys.map(NSEvent.removeMonitor)
        keys = nil
        durations?.menu.close()
        durations = nil
        TaskDrag.onCarry = nil
        popover.close()
        if engine?.lastState?.isRunning == true { run(.timerStop) }
        engine?.stop()
        engine = nil
        scene?.window.delegate = nil
        scene = nil
        listener.onColumnsChanged = nil
        // One board per process: the practice one lets go before the real.
        store?.core.close()
        store = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        Telemetry.practice = false
        if mode != .fake {
            UserDefaults.standard.set(true, forKey: Self.doneKey)
            UserDefaults.standard.removeObject(forKey: Self.stepKey)
        }
        finished(skipped)
    }

    // Closing the window keeps the place; the Dock icon brings it back.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        popover.close()
        sender.orderOut(nil)
        return false
    }
}

/// An accent ring round what to take or where to put it, drawn in as by a
/// marker (owner 2026-12-20). Takes no clicks.
// CUSTOM-VIEW: AppKit has no highlight control for a part of a view.
/// A marker: chisel ends, see-through, and darker where a stroke crosses
/// another (owner 2026-12-20). Each stroke is a layer of its own, so their
/// inks add up; one path would paint a crossing once.
// CUSTOM-VIEW: AppKit has no control that draws a marker line.
private class MarkerView: NSView {
    private static let width: CGFloat = 4
    private static let ink: CGFloat = 0.8
    private var strokes: [CAShapeLayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    var color: NSColor { .controlAccentColor }

    override func updateLayer() {
        for line in strokes { line.strokeColor = color.withAlphaComponent(Self.ink).cgColor }
    }

    func draw(_ paths: [CGPath], dashed: Bool = false, fresh: Bool) {
        while strokes.count < paths.count {
            let line = CAShapeLayer()
            line.fillColor = nil
            line.lineWidth = Self.width
            line.lineCap = .butt
            line.lineJoin = .round
            layer?.addSublayer(line)
            strokes.append(line)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, line) in strokes.enumerated() {
            line.path = index < paths.count ? paths[index] : nil
            line.lineDashPattern = dashed ? [14, 9] : nil
        }
        CATransaction.commit()
        needsDisplay = true
        guard fresh, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // One stroke after another, as a hand does.
        let time = Motion.Time.sweep / 2
        for (index, line) in strokes.prefix(paths.count).enumerated() {
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = index == 0 ? time : time / 4
            draw.beginTime = index == 0 ? 0 : CACurrentMediaTime() + time + Double(index - 1) * time / 4
            draw.fillMode = .backwards
            draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            line.add(draw, forKey: "draw")
        }
    }
}

/// The marker's arrow, thrown in an arc from the hand to where the task goes,
/// sagging below so the popover does not hide it.
private final class ArrowView: MarkerView {
    private var key = ""

    override var isFlipped: Bool { superview?.isFlipped ?? false }

    func show(_ ends: (CGPoint, CGPoint)?, key: String) {
        guard let (start, end) = ends else {
            self.key = ""
            return isHidden = true
        }
        let fresh = isHidden || key != self.key
        self.key = key
        isHidden = false
        draw(Self.strokes(from: start, to: end, down: isFlipped ? 1 : -1), fresh: fresh)
    }

    /// As a hand draws it: a deep swoop that drops from the box and whips up
    /// into the target, then the head in one go — two straight barbs, not
    /// quite even (owner 2026-12-20).
    private static func strokes(from a: CGPoint, to b: CGPoint, down: CGFloat) -> [CGPath] {
        let drop = min(190, max(60, hypot(b.x - a.x, b.y - a.y) * 0.34))
        let low = max(a.y * down, b.y * down) * down + down * drop
        let first = CGPoint(x: a.x + (b.x - a.x) * 0.08, y: a.y + (low - a.y) * 1.1)
        let second = CGPoint(x: a.x + (b.x - a.x) * 0.9, y: low + 24 * down)
        let shaft = CGMutablePath()
        shaft.move(to: a)
        shaft.addCurve(to: b, control1: first, control2: second)
        let back = atan2(second.y - b.y, second.x - b.x)
        func point(_ angle: CGFloat, _ length: CGFloat) -> CGPoint {
            CGPoint(x: b.x + cos(back + angle) * length, y: b.y + sin(back + angle) * length)
        }
        let head = CGMutablePath()
        head.move(to: point(0.62, 24))
        head.addLine(to: b)
        head.addLine(to: point(-0.55, 21))
        return [shaft, head]
    }
}

/// Circles a thing, or runs along a line between two.
private final class HighlightView: MarkerView {
    private var radius: CGFloat = 0
    private(set) var key = ""

    /// The step is done: the ring turns green.
    var done = false {
        didSet { needsDisplay = true }
    }

    override var color: NSColor { done ? .systemGreen : .controlAccentColor }

    /// `divider`: a dashed stroke down the rect, not a ring round it.
    func show(_ rect: NSRect?, radius: CGFloat, key: String, divider: Bool = false) {
        guard let rect else {
            self.key = ""
            return isHidden = true
        }
        let fresh = isHidden || key != self.key
        let moved = frame != rect || radius != self.radius
        self.key = key
        self.radius = radius
        isHidden = false
        guard fresh || moved else { return }
        frame = rect
        guard divider else { return draw(Self.ring(in: bounds, radius: radius), fresh: fresh) }
        let line = CGMutablePath()
        let count = max(2, Int(bounds.height / 8))
        for index in 0 ... count {
            let t = CGFloat(index) / CGFloat(count)
            let point = CGPoint(x: bounds.midX + 1.1 * sin(t * .pi * 5), y: bounds.maxY - t * bounds.height)
            index == 0 ? line.move(to: point) : line.addLine(to: point)
        }
        draw([line], dashed: true, fresh: fresh)
    }

    /// Once round the rect with continuous corners, a hand's wobble, and past
    /// the start a little wide, as a marker ends. The tail is its own stroke.
    private static func ring(in bounds: NSRect, radius: CGFloat) -> [CGPath] {
        let r = min(radius * 1.28, bounds.height / 2, bounds.width / 2)
        let power = 2 / 2.6
        var points: [CGPoint] = []
        // Corner centres, anticlockwise from the top left, and where each arc begins.
        let corners: [(CGFloat, CGFloat, CGFloat)] = [
            (bounds.minX + r, bounds.maxY - r, .pi / 2), (bounds.minX + r, bounds.minY + r, .pi),
            (bounds.maxX - r, bounds.minY + r, .pi * 1.5), (bounds.maxX - r, bounds.maxY - r, 0),
        ]
        for (x, y, start) in corners {
            for step in 0 ... 12 {
                let angle = start + .pi / 2 * CGFloat(step) / 12
                let c = cos(angle), s = sin(angle)
                points.append(CGPoint(
                    x: x + r * CGFloat(copysign(pow(abs(Double(c)), power), Double(c))),
                    y: y + r * CGFloat(copysign(pow(abs(Double(s)), power), Double(s)))
                ))
            }
        }
        // Straight sides in pieces too, so the wobble runs along them.
        var fine: [CGPoint] = []
        for (index, a) in points.enumerated() {
            let b = points[(index + 1) % points.count]
            let pieces = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 8))
            for piece in 0 ..< pieces {
                let t = CGFloat(piece) / CGFloat(pieces)
                fine.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        let total = fine.count + fine.count / 10
        let round = CGMutablePath(), past = CGMutablePath()
        for index in 0 ..< total {
            let point = fine[index % fine.count]
            let turn = CGFloat(index) / CGFloat(fine.count)
            // Outwards from the middle: two slow waves, and the drift at the end.
            let push = 1.1 * sin(turn * .pi * 5) + max(0, turn - 0.9) * 22
            let next = CGPoint(
                x: point.x + (point.x - bounds.midX) / (bounds.width / 2) * push,
                y: point.y + (point.y - bounds.midY) / (bounds.height / 2) * push
            )
            if index < fine.count {
                index == 0 ? round.move(to: next) : round.addLine(to: next)
            } else {
                index == fine.count ? past.move(to: next) : past.addLine(to: next)
            }
        }
        return [round, past]
    }
}

/// A see-through plate behind one feature.
// CUSTOM-VIEW: a card has no control of its own.
private final class PlateView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
    }
}

private final class CoverView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }

    override func mouseDown(with event: NSEvent) {}
}

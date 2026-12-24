import AppKit
import YattFFIBindings
import YattUI

/// The main split item's content: the window titlebar strip (search + avatar),
/// the app header («Мои задачи», play, pomodoro) and the four columns in one
/// horizontal scroll. This view draws its own `content_bg` across the whole
/// item; the native inspector floats over its trailing edge.
///
/// Layout rules (phase 1.5):
/// - header and titlebar row use `NSStackView` + Auto Layout;
/// - only the column frames are laid out manually (equal share, 300 pt
///   minimum, horizontal scroll below that);
/// - the top inset comes from the view's safe area, never from a literal;
/// - the trailing edge follows the safe area, so the columns stop at the
///   inspector while the background runs underneath it.
final class BoardView: NSView {
    let store: BoardStore
    private let columnsScroll = SwipeScrollView()
    private var columnsContainer: ColumnsContainerView
    /// Hosted by the window's toolbar, beside the traffic lights.
    let spaceTabs = SpaceTabs()
    /// Room the tabs gain at the head when the traffic lights leave the bar.
    var headRoom: CGFloat = 0 {
        didSet { if headRoom != oldValue { needsLayout = true } }
    }
    private(set) lazy var tabScroller = TabScroller(spaceTabs)
    /// Another space is open; the host closes what belonged to the last one.
    var onSpaceSwitch: (() -> Void)?

    /// The window-wide footer: the v1 search glass and the timer island.
    /// It is hosted above the whole window by `MainWindowFactory`, so the
    /// inspector never moves it (owner 2026-12-21).
    let footer = WindowFooter()
    /// The v1 search glass: the folded button that stretches into the field
    /// (its `onText` narrows the board — the search is the filter, as in v1).

    /// Tap on any task row — the host opens the inspector (phase-1 fixture).
    /// The pane's task goes into a window of its own.
    var onPopOut: (() -> Void)?
    var onTaskTap: ((String) -> Void)? {
        didSet { columnsContainer.onTaskTap = onTaskTap }
    }
    /// «?» in the toolbar: the host opens the help sheet.
    var onArchive: (() -> Void)?
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkip: (() -> Void)?
    /// Tap on the pill's chevron — the durations popover (phase 4c/4d).
    var onPomodoroMenu: (() -> Void)?

    /// The chevron the durations menu anchors to.
    private(set) weak var pomodoroAnchorView: NSView?
    private var timerState: TimerState?
    private var timerBar: TimerBar { footer.timerBar }

    /// Under the column headers. It stands outside the scroll view, so a
    /// rubber-banding board does not carry its end into sight.
    private let headerRule = Hairline()
    /// What the sidebar and the inspector leave of the board. A view, not a
    /// guide: its move is what lays the board out anew.
    private let room = NSView()

    // MARK: - Onboarding geometry

    var timerFrame: NSRect { footer.convert(timerBar.playFrame, to: self) }

    func onboardingColumn(_ id: ColumnId?) -> NSRect? {
        guard let id, let editor = columnsContainer.editor(id), let column = editor.enclosingColumn else { return nil }
        return convert(column.bounds, from: column)
    }

    /// A task's own plate (the ⌥ and drag one); `nil` row is the «new task» line.
    func onboardingPlate(_ rowId: String?, in id: ColumnId) -> NSRect? {
        guard let editor = columnsContainer.editor(id) else { return nil }
        guard let rowId else { return convert(editor.placeholderArea, from: editor) }
        guard let index = editor.rows.firstIndex(where: { $0.id == rowId }),
              let area = editor.rowArea(index)
        else { return nil }
        return convert(area, from: editor)
    }

    func setDurationsMenu(open: Bool) {
        timerBar.menuOpen = open
    }

    /// A cycle under way, running or paused.
    var inPomodoro: Bool { timerState.map { $0.phase != .idle && $0.mode == .pomodoro } ?? false }

    /// A tick made outside the columns (the pane) glides on the board too.
    func tick(_ taskId: String, _ change: () -> Void) {
        columnsContainer.tick(taskId, change)
    }

    /// ADHD mode on or off: the columns are laid again.
    func applyFocusMode() {
        needsLayout = true
        columnsContainer.needsLayout = true
        layoutSubtreeIfNeeded()
        columnsContainer.needsDisplay = true
    }

    func updateTimerState(_ state: TimerState) {
        timerState = state
        refreshTimerBars()
    }

    /// The capsule in the footer, by the timer's state.
    func refreshTimerBars() {
        timerBar.show(timerState)
        needsLayout = true
    }

    /// Стопка тостов над островком (owner 2026-12-19).
    var toasts: ToastCenter { footer.toasts }

    /// The report of a crash since the last launch (owner 2026-12-18).
    /// `demo` (`YATT_CRASH_TOAST`) кладёт под пилюлю ещё и карточку, чтобы
    /// сравнить оба облика и посмотреть стопку.
    func showCrashToast(_ report: URL, demo: Bool = false) {
        if demo { toasts.add(CrashToast.card(report)) }
        toasts.add(CrashToast.pill(report))
    }

    /// Over the columns, in the middle of the footer (owner 2026-12-12).
    private func configureTimerBar() {
        timerBar.onPlay = { [weak self] in self?.onPlay?() }
        timerBar.onPomodoro = { [weak self] in self?.onPomodoro?() }
        timerBar.onStop = { [weak self] in self?.onStop?() }
        timerBar.onSkip = { [weak self] in self?.onSkip?() }
        timerBar.onMenu = { [weak self] anchor in
            self?.pomodoroAnchorView = anchor
            self?.onPomodoroMenu?()
        }
        refreshTimerBars()
    }

    /// With the sidebar the bar's row over the board holds nothing,
    /// so the columns' headers stand in it (owner 2026-12-22).
    var raised = false {
        didSet {
            guard raised != oldValue else { return }
            moveHead()
            needsLayout = true
        }
    }
    /// 0 — the headers' own row under the bar, 1 — in the bar's row.
    private var lift: CGFloat = 0
    /// In the bar's row the headers are as tall as the bar: their middle on
    /// the lights' line.
    private var headHeight: CGFloat {
        Layout.columnHeaderHeight + (Layout.titlebarHeight - Layout.columnHeaderHeight) * lift
    }

    /// The headers glide up into the bar's row and back, never jump.
    private func moveHead() {
        let to: CGFloat = raised ? 1 : 0
        let apply = { [weak self] (now: CGFloat) in
            self?.lift = now
            self?.needsLayout = true
        }
        guard window?.isVisible == true else { return apply(to) }
        Glide.value(self, "head", from: lift, to: to, law: PointSpring(spring: Motion.normal.eased), apply: apply)
    }

    /// Where the columns' headers end. The columns themselves start at the
    /// window's top and scroll away under all of it.
    var headerLine: CGFloat { safeAreaInsets.top * (1 - lift) + headHeight }

    /// Another screen, another pixel.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func layoutHeaderRule() {
        let area = room.frame
        if headerRule.superview == nil { addSubview(headerRule, positioned: .above, relativeTo: columnsScroll) }
        // It ends where the columns' lines begin: crossed, they would show
        // a darker dot.
        let line = Hairline.width(in: self)
        headerRule.frame = NSRect(
            x: area.minX, y: Hairline.snap(headerLine, in: self) - line, width: area.width, height: line
        )
    }

    /// Layer fills and cgColor snapshots do not follow appearance changes.
    /// Re-resolve explicitly against the view's NEW effective appearance: a
    /// bare `dynamic.cgColor` resolves in the stale `NSAppearance.current`.
    /// Also re-resolves the window background (NSWindow keeps a resolved one).
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
        invalidateDisplayRecursively()
        // The window keeps a resolved background; re-resolve it in the new
        // appearance (a dynamic color would draw with a stale context).
        var bg: NSColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = Palette.windowBG
        }
        window?.backgroundColor = bg ?? Palette.windowBG
    }

    /// Accent and other system color changes do not invalidate views: the
    /// board redraws its whole subtree, decorations re-resolve at draw time.
    @objc private func systemColorsChanged() {
        applyTheme()
        invalidateDisplayRecursively()
    }

    private func invalidateDisplayRecursively() {
        for view in subviews { invalidateTree(view) }
        needsDisplay = true
    }

    private func invalidateTree(_ view: NSView) {
        view.needsDisplay = true
        for sub in view.subviews { invalidateTree(sub) }
    }

    private func applyTheme() {
        // Resolve in the view's effective appearance: inside a bare
        // `dynamic.cgColor` the current appearance may be stale.
        var bg: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bg = Palette.contentBG.cgColor
        }
        layer?.backgroundColor = bg ?? Palette.contentBG.cgColor
    }

    init(store: BoardStore) {
        self.store = store
        self.columnsContainer = ColumnsContainerView(store: store)
        super.init(frame: .zero)
        columnsContainer.tabs = spaceTabs
        NotificationCenter.default.addObserver(
            self, selector: #selector(dressBar), name: HeadTuning.changed, object: nil
        )
        wantsLayer = true
        applyTheme()
        // Layer fills and cgColor-based decorations do not re-resolve dynamic
        // colors on their own: re-apply on theme and system color changes.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemColorsChanged),
            name: NSColor.systemColorsDidChangeNotification,
            object: nil
        )

        configureSpaceTabs()
        configureColumns()

        store.onChange = { [weak self] changed in
            self?.applySnapshots(columns: changed)
        }
        applySnapshots(columns: ColumnId.all)

        configureTimerBar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Rebuild only the given columns from the current store snapshots; the
    /// untouched columns keep their laid-out text (a full rebuild of a
    /// 500-row column is expensive).
    func applySnapshots(columns: [ColumnId]) {
        columnsContainer.applySnapshots(columns: columns)
        library?.reload()
    }

    // MARK: - The archive page

    /// Stands over the columns while the sidebar's «Archive» is chosen.
    private(set) var library: LibraryView?
    var onLibraryShown: ((Bool) -> Void)?
    /// The page's name in the bar's row, on the columns' names' line
    /// (owner 2026-12-23).
    private(set) lazy var libraryTitle = LibraryView.title()
    /// A space's sign changed; the store has no word of it.
    var onSpaceSign: (() -> Void)?

    func showLibrary(
        _ on: Bool, open: ((NoteEntry) -> Void)? = nil, openWindow: ((NoteEntry) -> Void)? = nil
    ) {
        guard on != (library != nil) else { return }
        library?.removeFromSuperview()
        library?.filter.view.removeFromSuperview()
        libraryTitle.removeFromSuperview()
        library = nil
        if on {
            flushPendingEdits()
            let view = LibraryView(store: store)
            view.onOpen = open
            view.onOpenWindow = openWindow
            view.onClose = { [weak self] in self?.showLibrary(false) }
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: room.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: room.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: columnsScroll.bottomAnchor),
            ])
            view.placeTitle(libraryTitle, in: self)
            library = view
            dressBar()
            view.reload()
            view.focusList()
        }
        columnsScroll.isHidden = on
        headerRule.isHidden = on
        dressBar()
        onLibraryShown?(on)
    }

    /// Full screen: the system's bar is away and only slides over.
    var barAway = false {
        didSet {
            dressBar()
            needsLayout = true
        }
    }
    private var libraryTop: NSLayoutConstraint?
    /// The bar's place for the archive's filter.
    weak var filterItem: NSToolbarItem?

    /// An ordinary bar takes every click on it, so the button stands in the
    /// bar itself; in full screen there is none, and it stands on the page,
    /// clear of the pane that lies over the board.
    private func placeFilter() {
        let holder = filterItem?.view
        guard let library else {
            // It leaves before its place in the bar closes.
            guard let button = holder?.subviews.first, !barAway else {
                filterItem?.isHidden = true
                return
            }
            Presence.set(button, shown: false, animated: window?.isVisible == true) { [weak self, weak button] in
                guard let self, self.library == nil else { return }
                filterItem?.isHidden = true
                button?.removeFromSuperview()
            }
            return
        }
        filterItem?.isHidden = barAway
        let button = library.filter.view
        guard !barAway, let holder else {
            Presence.set(button, shown: true, animated: false)
            return library.placeFilter(in: self, trailing: safeAreaLayoutGuide.trailingAnchor)
        }
        if button.superview !== holder {
            holder.subviews.forEach { $0.removeFromSuperview() }
            button.removeFromSuperview()
            holder.addSubview(button)
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                button.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            ])
            Presence.set(button, shown: false, animated: false)
            holder.layoutSubtreeIfNeeded()
        }
        Presence.set(button, shown: true, animated: window?.isVisible == true)
    }

    /// The archive's cards run up to the window's top under the board's own
    /// head, so the bar is clear over both. Only for comparison (`HeadTuning`)
    /// does the archive get an ordinary bar, which the system blurs under; in
    /// full screen there is none, and the cards end below the controls.
    @objc private func dressBar() {
        placeFilter()
        let native = library != nil && HeadTuning.archiveIsNative
        let below = native && barAway
        libraryTop?.isActive = false
        libraryTop = library.map {
            $0.topAnchor.constraint(equalTo: below ? safeAreaLayoutGuide.topAnchor : topAnchor)
        }
        libraryTop?.isActive = true
        library?.runsUnderBar = !below
        window?.titlebarAppearsTransparent = !barAway && !native
    }

    // MARK: - Cross-column focus (фаза 3b)

    /// Focus the target column's editor on the moved task (by TaskId) and
    /// scroll it into view — owner фаза 3b, «после переноса фокус переходит
    /// в целевую колонку на перенесённую задачу».
    func focusTask(taskId: String, in column: ColumnId) {
        columnsContainer.focusTask(taskId: taskId, in: column)
    }

    /// The caret on the first column's «new task» line.
    func focusNewTask() {
        guard let first = ColumnId.all.first else { return }
        columnsContainer.editor(first)?.focusNewTask()
    }

    /// The column currently holding the task with this TaskId (⌘Z of a
    /// cross-column move returns the task and the focus to its column).
    func columnContaining(taskId: String) -> ColumnId? {
        ColumnId.all.first { column in
            store.snapshot(column).contains { $0.taskId == taskId }
        }
    }

    #if DEBUG
        /// Test probe: the live editor of one column.
        func editorForProbe(_ column: ColumnId) -> ColumnTextView? {
            columnsContainer.editorForProbe(column)
        }
    #endif

    /// Undo/redo against the single Rust history stack (phase 4d: works from
    /// anywhere — the app menu, the header, the inspector, no first responder).
    /// When a column editor of this board holds the focus, its pending Rename
    /// is flushed first and it restores the caret by TaskId afterwards.
    func performUndo(redo: Bool) {
        // A table cell being typed in is saved first, so undo reverts it.
        if window?.firstResponder is TableView.Cell {
            window?.makeFirstResponder(nil)
        }
        (window?.firstResponder as? PageBodyTextView)?.flush()
        let editor = focusedColumnEditor()
        editor?.performUndo(redo: redo)
        guard editor == nil else { return }
        // No column focus (inspector, header, no first responder): the
        // command still goes through the shared stack; the editors re-apply
        // their snapshots through `store.onChange`. A pending Rename (typing
        // followed by an immediate menu click) is flushed first, so it lands
        // on the stack before the undo and is what the undo reverts.
        flushPendingEdits()
        do {
            try store.dispatch([redo ? Command.redo : Command.undo])
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    /// The focused column editor, or `nil` when the first responder is not an
    /// editor of this board.
    private func focusedColumnEditor() -> ColumnTextView? {
        guard let editor = window?.firstResponder as? ColumnTextView else { return nil }
        // The inspector page restores its own caret and flushes its rename.
        if editor.pageTaskId != nil { return editor }
        var view: NSView? = editor
        while let current = view {
            if current === self { return editor }
            view = current.superview
        }
        return nil
    }

    /// Commit any text still waiting for the 300 ms `Rename` debounce.
    func flushPendingEdits() {
        columnsContainer.flushPendingEdits()
    }

    // MARK: - Build

    // MARK: - Spaces

    private func configureSpaceTabs() {
        spaceTabs.onMove = { [weak self] id, index in
            do { try self?.store.moveSpace(id, to: index) } catch { NSSound.beep() }
        }
        spaceTabs.onSelect = { [weak self] id in
            self?.showLibrary(false)
            self?.selectSpace(id)
        }
        spaceTabs.onAdd = { [weak self] in
            guard let self, let window else { return }
            SpaceSheet.ask(
                L10n.Space.new, name: "", icon: SpaceIcons.standard, color: .systemGray, in: window
            ) { name, icon in
                do {
                    try self.store.createSpace(name: name)
                    self.setIcon(icon, for: self.store.currentSpace)
                } catch { NSSound.beep() }
            }
        }
        spaceTabs.onRename = { [weak self] id in
            guard let self, let space = store.spaces.first(where: { $0.id == id }) else { return }
            guard let window else { return }
            SpaceSheet.ask(
                L10n.Space.dialog, name: space.name, icon: SpaceIcons.of(id), color: SpacePalette.color(space.color) ?? .systemGray, in: window
            ) { name, icon in
                do { try self.store.renameSpace(id, name: name) } catch { NSSound.beep() }
                self.setIcon(icon, for: id)
            }
        }
        spaceTabs.onDelete = { [weak self] id in self?.deleteSpace(id) }
        spaceTabs.onColor = { [weak self] id, color in
            try? self?.store.setSpaceColor(id, color)
            guard let self else { return }
            spaceTabs.show(store.spaces, current: store.currentSpace)
        }
        spaceTabs.show(store.spaces, current: store.currentSpace)
        SpaceAccent.apply(store.spaces, current: store.currentSpace)
        store.onSpaceChange = { [weak self] in self?.rebuildColumns() }
        // Taken now: the store's reload redraws the old columns with the new
        // space's tasks, and a picture taken after it showed both at once.
        store.onSpaceWillChange = { [weak self] in
            guard let self else { return }
            keepPlaces()
            departing = snapshotColumns()
        }
    }

    /// Where every column of every space was left (owner 2026-12-23): another
    /// space, or a new column, builds them all anew.
    private var places: [ColumnId: ColumnTextView.Place] = [:]

    private func keepPlaces() {
        for column in columnsContainer.columns.map(\.id) {
            places[column] = columnsContainer.editor(column)?.place
        }
    }

    /// The swipe haptic covers a turn: the tab click and the keys stay quiet
    /// (owner 2026-12-19).
    func selectSpace(_ id: String) {
        flushPendingEdits()
        store.selectSpace(id)
    }

    private func rebuildColumns() {
        let switched = columnsContainer.spaceId != store.currentSpace
        // A new name or sign is repainted where it is: rebuilding the board
        // made every column's badge blink.
        if !switched, columnsContainer.columns != store.columns,
           columnsContainer.columns.map(\.id) == store.columns.map(\.id) {
            columnsContainer.restyle(store.columns)
        } else if switched || columnsContainer.columns != store.columns {
            flushPendingEdits()
            if !switched { keepPlaces() }
            let leaving = switched ? departing ?? snapshotColumns() : nil
            departing = nil
            let from = store.spaces.firstIndex { $0.id == columnsContainer.spaceId }
            let to = store.spaces.firstIndex { $0.id == store.currentSpace }
            columnsContainer = ColumnsContainerView(store: store)
            columnsContainer.onTaskTap = onTaskTap
            columnsContainer.tabs = spaceTabs
            columnsContainer.restore(places)
            columnsScroll.documentView = columnsContainer
            // Another space starts at its first column.
            if switched { columnsScroll.rewind() }
            needsLayout = true
            if let leaving, let from, let to { slide(leaving, forward: to > from) }
            if switched { onSpaceSwitch?() }
        }
        spaceTabs.show(store.spaces, current: store.currentSpace)
        SpaceAccent.apply(store.spaces, current: store.currentSpace)
        refreshTimerBars()
    }

    /// The next space that way, passing over those on their way out.
    private func neighbour(_ forward: Bool) -> String? {
        guard let at = store.spaces.firstIndex(where: { $0.id == store.currentSpace }) else { return nil }
        let rest = forward ? Array(store.spaces.dropFirst(at + 1)) : store.spaces.prefix(at).reversed()
        return rest.first { !spaceTabs.isDoomed($0.id) }?.id
    }

    private var departing: NSImage?

    private func snapshotColumns() -> NSImage? {
        let view = columnsScroll.contentView
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// The whole board travels over, the old space leaving as the new comes.
    private func slide(_ leaving: NSImage, forward: Bool) {
        layoutSubtreeIfNeeded()
        let width = columnsScroll.contentView.bounds.width
        let way = forward ? width : -width
        // From under the sidebar, where the picture was taken from too.
        let old = NSImageView(frame: NSRect(x: columnsScroll.contentView.bounds.minX - way, y: 0, width: width, height: leaving.size.height))
        old.image = leaving
        old.imageScaling = .scaleNone
        columnsContainer.addSubview(old)
        columnsContainer.wantsLayer = true
        let law = Motion.normal.eased
        let travel = CASpringAnimation(keyPath: "transform.translation.x")
        travel.fromValue = way + columnsScroll.takePulled()
        travel.toValue = 0
        travel.mass = law.mass
        travel.stiffness = law.stiffness
        travel.damping = law.damping
        travel.duration = travel.settlingDuration
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.removeFromSuperview() }
        columnsContainer.layer?.add(travel, forKey: "space")
        CATransaction.commit()
    }

    private func askName(_ title: String, _ value: String, symbol: String? = nil, _ done: @escaping (String) throws -> Void) {
        guard let window else { return }
        NamePrompt.ask(title, value, in: window, symbol: symbol) { name in
            do { try done(name) } catch { NSSound.beep() }
        }
    }

    private func setIcon(_ icon: String, for id: String) {
        SpaceIcons.set(icon, for: id)
        spaceTabs.showIcon(icon, for: id)
        onSpaceSign?()
    }

    private func deleteSpace(_ id: String) {
        guard let window, let space = store.spaces.first(where: { $0.id == id }) else { return }
        SpaceSheet.confirmDelete(
            space.name, icon: SpaceIcons.of(id), color: SpacePalette.color(space.color) ?? .systemGray, in: window
        ) { [weak self] in
            guard let self else { return }
            // The board leaves a space that is on its way out.
            if store.currentSpace == id,
               let next = store.spaces.first(where: { $0.id != id && !spaceTabs.isDoomed($0.id) }) {
                selectSpace(next.id)
            }
            spaceTabs.doom(id) { [weak self] in
                do { try self?.store.deleteSpace(id) } catch { NSSound.beep() }
            }
        }
    }

    /// ⌘1…⌘9 open the space at that place.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let number = event.charactersIgnoringModifiers.flatMap(Int.init),
           number >= 1, number <= store.spaces.count {
            showLibrary(false)
            selectSpace(store.spaces[number - 1].id)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func configureColumns() {
        columnsScroll.target = { [weak self] forward in
            guard let self, let id = neighbour(forward),
                  let space = store.spaces.first(where: { $0.id == id }) else { return nil }
            return SwipeTarget(icon: SpaceIcons.of(id), color: SpacePalette.color(space.color) ?? .systemGray)
        }
        columnsScroll.turn = { [weak self] forward in
            if let id = self?.neighbour(forward) { self?.selectSpace(id) }
        }
        columnsScroll.hasVerticalScroller = false
        columnsScroll.hasHorizontalScroller = false
        columnsScroll.autohidesScrollers = true
        // Horizontal overshoot (owner feedback 2026-12-12: «должен быть
        // овершут, сейчас плотно замыкается»): the board may overflow under
        // the inspector (below the 300 pt minimums) and springs back.
        columnsScroll.horizontalScrollElasticity = .allowed
        // Sideways only: the whole board must not pull up or down.
        columnsScroll.verticalScrollElasticity = .none
        columnsScroll.drawsBackground = false
        // Its head stands in the bar's row when raised: inset for the bar, the
        // headers there drew but took no click.
        columnsScroll.automaticallyAdjustsContentInsets = false
        columnsScroll.borderType = .noBorder
        columnsScroll.documentView = columnsContainer
        columnsScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnsScroll)
        room.isHidden = true
        room.translatesAutoresizingMaskIntoConstraints = false
        addSubview(room)

        NSLayoutConstraint.activate([
            room.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            room.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            room.topAnchor.constraint(equalTo: topAnchor),
            room.bottomAnchor.constraint(equalTo: bottomAnchor),
            // Under the sidebar's glass: scrolled sideways, the columns show
            // through it (owner 2026-12-23). At rest the first one starts at
            // its edge (`SwipeScrollView.lead`).
            columnsScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            columnsScroll.topAnchor.constraint(equalTo: topAnchor),
            columnsScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            // Under the inspector's glass too (owner 2026-12-23), its last
            // column scrolling out from there (`SwipeScrollView.trail`).
            columnsScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        defer { layoutHeaderRule() }
        // The sidebar came or went: the first column starts at its edge, not
        // where the old offset left it.
        if room.frame.minX != columnsScroll.lead {
            columnsScroll.lead = room.frame.minX
            columnsScroll.rewind()
            // The scroll view tiles after this pass and keeps the old place.
            DispatchQueue.main.async { [weak self] in self?.columnsScroll.rewind() }
        }
        // The inspector came, went or changed its width: the scroll stays
        // where it was, held to the new end.
        let trail = max(bounds.maxX - room.frame.maxX, 0)
        if trail != columnsScroll.trail {
            columnsScroll.trail = trail
            let at = columnsScroll.contentView.bounds.origin
            columnsScroll.contentView.scroll(to: at)
        }
        // Traffic lights, search and help keep their room.
        // The board runs under the pane: only what the pane leaves counts.
        // Traffic lights (96), help and the gaps (88), and the search as
        // wide as it now is.
        tabScroller.room = safeAreaRect.width - 168 + headRoom
        // Told on every pass: another space or set of columns brings new
        // ones, which know nothing of the raised row.
        columnsContainer.headRow = headHeight
        columnsContainer.headHeight = headerLine
        var viewport = columnsScroll.contentView.bounds.size
        viewport.width -= columnsScroll.lead + columnsScroll.trail
        guard viewport.width > 0, viewport.height > 0 else { return }

        // Equal share of the main area, never below 300 pt. Below that the
        // document keeps every column at 300 and the scroll view scrolls
        // sideways. The count comes from the column list, not a token, so a
        // new column joins the loop without layout changes.
        let columnCount = FocusMode.isOn ? 1 : CGFloat(ColumnId.all.count)
        let columnWidth = max(viewport.width / columnCount, Layout.columnMinWidth)
        let containerWidth = columnWidth * columnCount
        let containerFrame = NSRect(
            x: 0,
            y: 0,
            width: containerWidth,
            height: viewport.height
        )
        if columnsContainer.frame != containerFrame {
            columnsContainer.frame = containerFrame
        }
        columnsContainer.layoutColumns(width: columnWidth, height: viewport.height)
    }

}

/// The window-wide footer overlay: the timer island and the toast stack
/// in its row. It covers the window only to
/// position its children; every empty point falls through to the board or
/// the inspector underneath (owner 2026-12-21: one footer for the window).
final class WindowFooter: NSView {
    let timerBar = TimerBar()
    private var timerWidth: CGFloat = 0

    /// Стопка тостов над островком (owner 2026-12-19).
    lazy var toasts: ToastCenter = ToastCenter(host: self) { [weak self] view in
        guard let self else { return }
        // Под пилюлей: тост выезжает из-за островка, она рисуется поверх.
        self.addSubview(view, positioned: .below, relativeTo: self.timerBar)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(timerBar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = timerBar.fittingWidth
        let frame = NSRect(
            x: (bounds.maxX - width - 8).rounded(),
            y: bounds.maxY - (Layout.columnFooterHeight + TimerBar.height) / 2,
            width: width, height: TimerBar.height
        )
        // Other buttons: the island flows to its new width about its middle.
        // A resize of the window moves it at once.
        let changed = timerWidth > 0 && abs(width - timerWidth) > 0.5
        timerWidth = width
        if changed, window != nil, !timerBar.isMorphing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            Glide.span(timerBar, x: frame.minX, width: width, spring: Motion.slow.eased)
        } else if !Glide.isMoving(timerBar) {
            timerBar.frame = frame
        }
        // Тосты — по центру в ряду кнопок (the view is flipped), поверх
        // занявшего центр; после островка, чтобы читать его новое место.
        toasts.place(
            centerX: bounds.midX, anchorY: bounds.maxY - (Layout.columnFooterHeight - TimerBar.height) / 2,
            rowHeight: TimerBar.height
        )
    }

    /// The overlay itself is never a target; only its controls and toasts are.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Flipped container inside the horizontal scroll view: lays out the four
/// columns and draws the column dividers.
final class ColumnsContainerView: NSView {
    private let store: BoardStore
    private var columnViews: [ColumnView] = []
    let spaceId: String
    private(set) var columns: [ColumnInfo]
    private let columnMenu: ColumnMenu
    var tabs: SpaceTabs?
    private let addColumn = HeaderControl(L10n.ColumnMenu.newColumn)
    private let addColumnGlyph = NSImageView()
    private var drag: TaskDrag?
    private let slide = TaskSlide()

    func restyle(_ next: [ColumnInfo]) {
        columns = next
        columnViews.forEach { $0.restyle() }
    }

    func tick(_ taskId: String, _ change: () -> Void) {
        slide.run(taskId: taskId, editors: columnViews.map(\.editor), spring: Motion.slow.bouncy1, change: change)
    }
    /// Tap on any task row in any column.
    var onTaskTap: ((String) -> Void)? {
        didSet { columnViews.forEach { $0.onTaskTap = onTaskTap } }
    }

    override var isFlipped: Bool { true }

    init(store: BoardStore) {
        self.store = store
        spaceId = store.currentSpace
        columns = store.columns
        columnMenu = ColumnMenu(store: store)
        super.init(frame: .zero)
        for column in ColumnId.all {
            let view = ColumnView(column: column, store: store)
            view.headRow = headRow
            view.headHeight = headHeight
            columnViews.append(view)
            addSubview(view)
            view.editor.onSlide = { [weak self] taskId, change in
                guard let self else { return change() }
                self.slide.run(taskId: taskId, editors: self.columnViews.map(\.editor), change: change)
            }
            view.editor.onTick = { [weak self] taskId, change in
                guard let self else { return change() }
                self.slide.run(
                    taskId: taskId, editors: self.columnViews.map(\.editor),
                    spring: Motion.slow.bouncy1, change: change
                )
            }
            view.editor.onTickMany = { [weak self] taskIds, change in
                guard let self else { return change() }
                self.slide.run(
                    taskIds: taskIds, editors: self.columnViews.map(\.editor),
                    spring: Motion.slow.bouncy1, change: change
                )
            }
            view.onSweep = { [weak self] in self?.sweepDone(column) }
            view.editor.peers = { [weak self] in self?.columnViews.map(\.editor) ?? [] }
            view.editor.onDragTask = { [weak self] taskId, event in
                self?.dragTask(taskId, from: column, event: event)
            }
        }
        columnMenu.willChange = { [weak self] in self?.flushPendingEdits() }
        columnMenu.editTitle = { [weak self] id in
            self?.columnViews.first { $0.column == id }?.editTitle()
        }
        for (column, view) in zip(columns, columnViews) {
            view.headerMenu = columnMenu.menu(for: column.id)
        }
        columnViews.forEach { $0.footer = Layout.columnFooterHeight }
        for (column, view) in zip(columns.map(\.id), columnViews) {
            view.onTitle = { [weak self, weak view] anchor in
                guard let menu = self?.columnMenu, let now = menu.info(column) else { return }
                menu.pickIcon(now, at: anchor) { view?.preview($0) }
            }
            view.onRename = { [weak self] name in
                guard let menu = self?.columnMenu, let now = menu.info(column) else { return }
                menu.rename(now, to: name)
            }
        }
        addColumnGlyph.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addColumnGlyph.contentTintColor = Palette.iconRest
        addColumnGlyph.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        addColumn.addSubview(addColumnGlyph)
        addColumn.fills = true
        addColumn.onHover = { [weak self] over in
            self?.addColumnGlyph.contentTintColor = over ? Palette.iconHover : Palette.iconRest
        }
        addColumn.toolTip = L10n.ColumnMenu.newColumn
        addColumn.onClick = { [weak self] in self?.askColumn() }
        // Shows only under the mouse, at the last column's header.
        Presence.set(addColumn, shown: false, animated: false)
        addSubview(addColumn)
        applySnapshots(columns: ColumnId.all)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var lastHeader = NSRect.zero

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: lastHeader, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        Presence.set(addColumn, shown: true)
        columnViews.last?.plusShown = true
    }

    override func mouseExited(with event: NSEvent) {
        Presence.set(addColumn, shown: false)
        columnViews.last?.plusShown = false
    }

    /// Everything finished in `column` goes to the end of «Готово», one undo.
    private func sweepDone(_ column: ColumnId) {
        flushPendingEdits()
        let picked = DoneSweep.pick(store.snapshot(column))
        guard let target = store.columns.first(where: { $0.done })?.id, !picked.roots.isEmpty else { return }
        slide.run(taskIds: picked.all, editors: columnViews.map(\.editor), spring: Motion.slow.bouncy1) {
            do {
                try store.dispatch([.move(ids: picked.roots, to: target, after: nil)])
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
        }
    }

    private func askColumn() {
        if let window { columnMenu.add(in: window) }
    }

    func restore(_ places: [ColumnId: ColumnTextView.Place]) {
        for view in columnViews { view.place = places[view.column] }
    }

    func editor(_ column: ColumnId) -> ColumnTextView? {
        columnViews.first { $0.column == column }?.editor
    }

    func applySnapshots(columns: [ColumnId]) {
        let set = Set(columns)
        for view in columnViews where set.contains(view.column) {
            // The search narrows the board (v1 SetFilter): the filtered rows.
            view.apply(snapshot: store.visibleSnapshot(view.column))
        }
    }

    private func dragTask(_ taskId: String, from column: ColumnId, event: NSEvent) {
        flushPendingEdits()
        let drag = TaskDrag(
            store: store, editors: columnViews.filter { !$0.isHidden }.map { ($0.column, $0.editor) }
        )
        self.drag = drag
        drag.tabs = tabs
        drag.run(taskId: taskId, from: column, event: event)
    }

    func flushPendingEdits() {
        for view in columnViews {
            view.flushPendingEdits()
        }
    }

    // MARK: - Cross-column focus (фаза 3b)

    func focusTask(taskId: String, in column: ColumnId) {
        guard let view = columnViews.first(where: { $0.column == column }) else { return }
        view.editor.focusTaskFromBoard(taskId: taskId)
    }

    #if DEBUG
        /// Stress/test probe: the live editor of one column.
        func editorForProbe(_ column: ColumnId) -> ColumnTextView? {
            columnViews.first { $0.column == column }?.editor
        }
    #endif

    /// The column the focus mode keeps: the one the time is counted in.
    private var focused: ColumnId? {
        let tracked = store.spaces.first { $0.id == store.currentSpace }?.tracked ?? store.settings.workingColumn
        return columnViews.first { $0.column == tracked }?.column
    }

    /// The headers' own row, at the foot of the head.
    var headRow = Layout.columnHeaderHeight {
        didSet {
            guard headRow != oldValue else { return }
            columnViews.forEach { $0.headRow = headRow }
            needsLayout = true
        }
    }
    /// From the window's top to the headers' line.
    var headHeight = Layout.columnHeaderHeight {
        didSet {
            guard headHeight != oldValue else { return }
            columnViews.forEach { $0.headHeight = headHeight }
            needsLayout = true
            layoutRules()
        }
    }
    func layoutColumns(width: CGFloat, height: CGFloat) {
        lastHeader = NSRect(
            x: CGFloat(columnViews.count - 1) * width, y: headHeight - headRow,
            width: width, height: headRow
        )
        updateTrackingAreas()
        let alone = FocusMode.isOn ? focused : nil
        addColumn.isHidden = alone != nil
        for (index, view) in columnViews.enumerated() {
            view.isHidden = alone != nil && view.column != alone
            view.editor.focusOne = alone == view.column
            if view.column == alone {
                // Narrow, in the middle: nothing else to look at.
                let narrow = min(bounds.width, 560)
                view.frame = CGRect(x: ((bounds.width - narrow) / 2).rounded(), y: 0, width: narrow, height: height)
                continue
            }
            let frame = CGRect(
                x: CGFloat(index) * width,
                y: 0,
                width: width,
                height: height
            )
            if view.frame != frame { view.frame = frame }
        }
        // The «+» stands at the header's right edge, its ink on the margin.
        if let last = columnViews.last {
            addColumn.frame = NSRect(
                x: last.frame.maxX - Layout.columnHeaderPadX - ColumnView.plusRoom + 5,
                y: headHeight - (headRow + 24) / 2, width: 24, height: 24
            )
        }
        layoutRules()
    }

    /// Between the columns only, none at the board's outer edges (owner
    /// feedback 2026-12-12).
    private var rules: [Hairline] = []

    private func layoutRules() {
        let count = FocusMode.isOn ? 0 : max(0, columnViews.count - 1)
        while rules.count > count { rules.removeLast().removeFromSuperview() }
        while rules.count < count {
            let rule = Hairline()
            addSubview(rule, positioned: .below, relativeTo: nil)
            rules.append(rule)
        }
        let line = Hairline.width(in: self), top = Hairline.snap(headHeight, in: self)
        for (index, rule) in rules.enumerated() {
            let x = CGFloat(index + 1) * (bounds.width / CGFloat(columnViews.count))
            rule.frame = NSRect(
                x: Hairline.snap(x - line / 2, in: self), y: top, width: line, height: max(0, bounds.height - top)
            )
        }
    }

    /// Another screen, another pixel.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutRules()
    }
}

/// ADHD mode (owner 2026-12-13): only the working column, one task lit.
enum FocusMode {
    static let key = "cherry.focusMode"
    static let autoKey = "cherry.focusOnPomodoro"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    static let frameKey = "cherry.frameBeforeFocus"
    static let changed = Notification.Name("cherry.focusModeChanged")
    /// Narrower, «?» fell out of the bar and the space's name was cut.
    static let windowSize = NSSize(width: 380, height: 360)
}

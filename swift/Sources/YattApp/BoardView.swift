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
    private let store: BoardStore
    private let columnsScroll = NSScrollView()
    private var columnsContainer: ColumnsContainerView
    /// Hosted by the window's toolbar, beside the traffic lights.
    let spaceTabs = SpaceTabs()
    /// Another space is open; the host closes what belonged to the last one.
    var onSpaceSwitch: (() -> Void)?

    private let appTitle = designLabel(
        Strings.appTitle,
        size: Typography.appTitleSize,
        lineHeight: Typography.appTitleLineHeight,
        weight: Typography.appTitleWeight,
        color: Palette.textTitle
    )
    private let playButton = GlassButton(
        frame: .zero,
        glyphs: [
            .init(
                content: .symbol(SymbolName.playFill),
                size: Typography.toolbarPlayIconSize,
                color: Palette.headerGlyph,
                frame: CGRect(x: 11.5, y: 11.5, width: 13, height: 13)
            ),
        ],
        style: .glass
    )
    private let pomodoroButton = GlassButton(
        frame: .zero,
        glyphs: [
            .init(
                content: .text(SymbolName.tomato),
                size: Typography.pomodoroSize,
                color: Palette.textPrimary,
                frame: CGRect(x: 10, y: 5.5, width: 20, height: 25)
            ),
            .init(
                content: .symbol(SymbolName.chevronDown),
                size: Typography.chevronSize,
                color: Palette.headerGlyphMuted,
                frame: CGRect(x: 36, y: 13, width: 12, height: 10),
                weight: .semibold
            ),
        ],
        style: .glass
    )
    /// The v1 search glass: the folded button that stretches into the field
    /// (its `onText` narrows the board — the search is the filter, as in v1).
    /// Hosted by the window's native toolbar (`yatt.search` item).
    let searchGlass = SearchGlass()

    /// The header's own controls (title, play, 🍅) — the row under the
    /// toolbar, in the board (mock: the header comes after the titlebar
    /// strip; owner 2026-12-12).
    private let headerRow = NSStackView()

    /// The native help button (owner request 2026-12-12): a plain, borderless
    /// round «?» — no bezel, no glass (owner feedback on the first try).
    private let helpButton = NSButton(image: NSImage(), target: nil, action: nil)

    /// Tap on any task row — the host opens the inspector (phase-1 fixture).
    var onTaskTap: ((String) -> Void)? {
        didSet { columnsContainer.onTaskTap = onTaskTap }
    }
    var onSearchText: ((String) -> Void)?
    /// The native «?» button at the bottom-right corner (owner request
    /// 2026-12-12): the host opens the help sheet.
    var onHelp: (() -> Void)?
    var onPlay: (() -> Void)?
    var onPomodoro: (() -> Void)?
    /// Tap on the pill's chevron — the durations popover (phase 4c/4d).
    var onPomodoroMenu: (() -> Void)?

    /// The pill the durations menu anchors to.
    var pomodoroAnchorView: NSView { pomodoroButton }

    /// Phase 4c: ▶/⏸ by the timer state — system SF Symbols and system
    /// colors until the owner draws the states (DESIGN-TODO: the «идёт» and
    /// «пауза» states are not in the mock yet).
    func updateTimerState(_ state: TimerState) {
        let running = state.isRunning
        let symbol = running ? SymbolName.pauseFill : SymbolName.playFill
        if currentPlaySymbol != symbol {
            currentPlaySymbol = symbol
            playButton.setGlyphs([
                .init(
                    content: .symbol(symbol),
                    size: Typography.toolbarPlayIconSize,
                    color: Palette.headerGlyph,
                    frame: CGRect(x: 11.5, y: 11.5, width: 13, height: 13)
                ),
            ])
        }
        // v1 tooltips: «Пауза» while running, «Секундомер» at idle
        // (the play button starts a stopwatch), «Продолжить» when paused.
        playButton.toolTip = running
            ? "Пауза"
            : (state.phase == .idle ? "Секундомер" : "Продолжить")

        // Phase 4d (owner 2026-12-12): while the pomodoro runs, its own
        // button is the cancel (stop), not the pause — the pause of the
        // running phase belongs to the ▶ button. The tomato keeps the
        // glyph frame and the tap region of the first glyph.
        if running && state.mode == .pomodoro {
            pomodoroButton.toolTip = "Стоп"
            pomodoroButton.setGlyphs([
                .init(
                    content: .symbol(SymbolName.stopFill),
                    size: Typography.toolbarPlayIconSize,
                    color: Palette.headerGlyph,
                    frame: CGRect(x: 10, y: 5.5, width: 20, height: 25)
                ),
                pomodoroChevronGlyph,
            ])
        } else {
            pomodoroButton.toolTip = running ? "Пауза" : "Помидор"
            pomodoroButton.setGlyphs([pomodoroTomatoGlyph, pomodoroChevronGlyph])
        }
    }

    /// The two glyph sets of the 🍅 pill (with and without the running
    /// stop state) so `setGlyphs` can diff them.
    private var pomodoroTomatoGlyph: GlassButton.Glyph {
        .init(
            content: .text(SymbolName.tomato),
            size: Typography.pomodoroSize,
            color: Palette.textPrimary,
            frame: CGRect(x: 10, y: 5.5, width: 20, height: 25)
        )
    }

    private var pomodoroChevronGlyph: GlassButton.Glyph {
        .init(
            content: .symbol(SymbolName.chevronDown),
            size: Typography.chevronSize,
            color: Palette.headerGlyphMuted,
            frame: CGRect(x: 36, y: 13, width: 12, height: 10),
            weight: .semibold
        )
    }

    private var currentPlaySymbol: String = SymbolName.playFill

    override init(frame frameRect: NSRect) {
        fatalError("use init(store:)")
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

        configureToolbarViews()
        configureHeaderRow()
        configureColumns()
        configureHelpButton()

        store.onChange = { [weak self] changed in
            self?.applySnapshots(columns: changed)
        }
        applySnapshots(columns: ColumnId.all)

        // Every keystroke of the search field narrows the board.
        searchGlass.onText = { [weak self] in self?.onSearchText?($0) }
        playButton.setAction { [weak self] in self?.onPlay?() }
        pomodoroButton.setAction { [weak self] in self?.onPomodoro?() }
        // The 🍅 pill has two tap targets (owner phase 4c): the tomato
        // starts or pauses, the chevron opens the durations popover. A click
        // on the padding runs the whole-button action (start or pause).
        pomodoroButton.onGlyphTap = { [weak self] index in
            guard let self else { return }
            if index == 1 {
                self.onPomodoroMenu?()
            } else {
                self.onPomodoro?()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Rebuild only the given columns from the current store snapshots; the
    /// untouched columns keep their laid-out text (a full rebuild of a
    /// 500-row column is expensive).
    func applySnapshots(columns: [ColumnId]) {
        columnsContainer.applySnapshots(columns: columns)
    }

    // MARK: - Search-as-filter (v1 SetFilter)

    /// The search text narrows the board (trim + blank = no filter live in
    /// `BoardStore.setFilter`).
    func setFilter(_ text: String) {
        store.setFilter(text)
    }

    // MARK: - Cross-column focus (фаза 3b)

    /// Focus the target column's editor on the moved task (by TaskId) and
    /// scroll it into view — owner фаза 3b, «после переноса фокус переходит
    /// в целевую колонку на перенесённую задачу».
    func focusTask(taskId: String, in column: ColumnId) {
        columnsContainer.focusTask(taskId: taskId, in: column)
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

    /// The search glass is hosted by the toolbar's `yatt.search` item; the
    /// host keeps the full open-field size so the glass folds from the right.
    private func configureToolbarViews() {        searchGlass.host.translatesAutoresizingMaskIntoConstraints = false
        searchGlass.host.widthAnchor.constraint(equalToConstant: SearchGlass.open).isActive = true
        searchGlass.host.heightAnchor.constraint(equalToConstant: SearchGlass.height).isActive = true
    }

    private func configureHeaderRow() {
        configureSpaceTabs()

        appTitle.translatesAutoresizingMaskIntoConstraints = false
        appTitle.maximumNumberOfLines = 1
        appTitle.lineBreakMode = .byClipping
        // The header must not run under the inspector when the main area gets
        // narrow: the title truncates, the buttons keep their size.
        appTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.widthAnchor.constraint(equalToConstant: Layout.playWidth).isActive = true
        playButton.heightAnchor.constraint(equalToConstant: Layout.headerButtonHeight).isActive = true

        pomodoroButton.translatesAutoresizingMaskIntoConstraints = false
        pomodoroButton.widthAnchor.constraint(equalToConstant: Layout.pomodoroWidth).isActive = true
        pomodoroButton.heightAnchor.constraint(equalToConstant: Layout.headerButtonHeight).isActive = true

        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = Layout.buttonGap
        headerRow.addArrangedSubview(appTitle)
        headerRow.addArrangedSubview(playButton)
        headerRow.addArrangedSubview(pomodoroButton)
        headerRow.setCustomSpacing(Layout.titleGap, after: appTitle)
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerRow)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.titleLeft),
            // The header comes after the toolbar (owner 2026-12-12: «он в
            // макете идет ПОСЛЕ тулбара»): the bar's safe area, then the row.
            // DESIGN-TODO: fullscreen has no toolbar, so the safe area top is
            // 0 and the header sits at the screen edge; the mock has no
            // fullscreen state to copy.
            headerRow.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: Layout.headerHeight),
            headerRow.trailingAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor,
                constant: -Layout.titleLeft
            ),
        ])
    }

    // MARK: - Spaces

    private func configureSpaceTabs() {
        spaceTabs.translatesAutoresizingMaskIntoConstraints = false
        spaceTabs.onSelect = { [weak self] id in self?.selectSpace(id) }
        spaceTabs.onAdd = { [weak self] in
            self?.askName("Новый спейс", "") { try self?.store.createSpace(name: $0) }
        }
        spaceTabs.onRename = { [weak self] id in
            guard let self, let space = store.spaces.first(where: { $0.id == id }) else { return }
            askName("Название спейса", space.name) { try self.store.renameSpace(id, name: $0) }
        }
        spaceTabs.onDelete = { [weak self] id in self?.deleteSpace(id) }
        spaceTabs.show(store.spaces, current: store.currentSpace)
        store.onSpaceChange = { [weak self] in self?.rebuildColumns() }
    }

    func selectSpace(_ id: String) {
        flushPendingEdits()
        store.selectSpace(id)
    }

    private func rebuildColumns() {
        let switched = columnsContainer.spaceId != store.currentSpace
        if switched || columnsContainer.columns != store.columns {
            flushPendingEdits()
            columnsContainer = ColumnsContainerView(store: store)
            columnsContainer.onTaskTap = onTaskTap
            columnsContainer.tabs = spaceTabs
            columnsScroll.documentView = columnsContainer
            needsLayout = true
            if switched { onSpaceSwitch?() }
        }
        spaceTabs.show(store.spaces, current: store.currentSpace)
    }

    private func askName(_ title: String, _ value: String, _ done: @escaping (String) throws -> Void) {
        guard let window else { return }
        NamePrompt.ask(title, value, in: window) { name in
            do { try done(name) } catch { NSSound.beep() }
        }
    }

    private func deleteSpace(_ id: String) {
        guard let window else { return }
        do {
            try store.deleteSpace(id)
        } catch {
            let alert = NSAlert()
            alert.messageText = "В спейсе есть задачи"
            alert.informativeText = "Удалить можно только пустой спейс. Перенесите или удалите задачи."
            alert.beginSheetModal(for: window)
        }
    }

    /// ⌘1…⌘9 open the space at that place.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let number = event.charactersIgnoringModifiers.flatMap(Int.init),
           number >= 1, number <= store.spaces.count {
            selectSpace(store.spaces[number - 1].id)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func configureColumns() {
        columnsScroll.hasVerticalScroller = false
        columnsScroll.hasHorizontalScroller = true
        columnsScroll.autohidesScrollers = true
        // Horizontal overshoot (owner feedback 2026-12-12: «должен быть
        // овершут, сейчас плотно замыкается»): the board may overflow under
        // the inspector (below the 300 pt minimums) and springs back.
        columnsScroll.horizontalScrollElasticity = .allowed
        columnsScroll.drawsBackground = false
        columnsScroll.borderType = .noBorder
        columnsScroll.documentView = columnsContainer
        columnsScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnsScroll)

        NSLayoutConstraint.activate([
            columnsScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            columnsScroll.topAnchor.constraint(equalTo: headerRow.bottomAnchor),
            columnsScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            // Stop at the inspector: the pane floats over the background,
            // the interactive columns keep the safe (main) area.
            columnsScroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
    }

    /// The system's large round «?» button at the bottom-right corner (owner
    /// 2026-12-12: no Liquid Glass).
    private func configureHelpButton() {
        // The system's round «?» button.
        helpButton.bezelStyle = .helpButton
        helpButton.controlSize = .large
        helpButton.title = ""
        helpButton.setAccessibilityLabel("Справка")
        helpButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(helpButton)

        NSLayoutConstraint.activate([
            helpButton.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor,
                constant: -Layout.helpButtonInset
            ),
            helpButton.bottomAnchor.constraint(
                equalTo: safeAreaLayoutGuide.bottomAnchor,
                constant: -Layout.helpButtonInset
            ),
        ])

        helpButton.target = self
        helpButton.action = #selector(helpTapped)
    }

    @objc private func helpTapped() {
        onHelp?()
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let viewport = columnsScroll.contentView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }

        // Equal share of the main area, never below 300 pt. Below that the
        // document keeps every column at 300 and the scroll view scrolls
        // sideways. The count comes from the column list, not a token, so a
        // new column joins the loop without layout changes.
        let columnCount = CGFloat(ColumnId.all.count)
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

/// Flipped container inside the horizontal scroll view: lays out the four
/// columns and draws the header underline + column dividers.
private final class ColumnsContainerView: NSView {
    private let store: BoardStore
    private var columnViews: [ColumnView] = []
    let spaceId: String
    let columns: [ColumnInfo]
    private let columnMenu: ColumnMenu
    var tabs: SpaceTabs?
    private let addColumn = NSButton()
    private var drag: TaskDrag?
    private let slide = TaskSlide()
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
                    spring: Tuning.slight, change: change
                )
            }
            view.editor.onDragTask = { [weak self] taskId, event in
                self?.dragTask(taskId, from: column, event: event)
            }
        }
        columnMenu.willChange = { [weak self] in self?.flushPendingEdits() }
        for (index, column) in columns.enumerated() where columnViews.indices.contains(index) {
            columnViews[index].headerMenu = columnMenu.menu(for: column, at: index, of: columns.count)
        }
        addColumn.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Новая колонка")
        addColumn.isBordered = false
        addColumn.contentTintColor = Palette.textSecondary
        addColumn.toolTip = "Новая колонка"
        addColumn.target = self
        addColumn.action = #selector(askColumn)
        // Shows only under the mouse, at the last column's header.
        addColumn.alphaValue = 0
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
        Glide.alpha(addColumn, to: 1, law: Tuning.drag)
    }

    override func mouseExited(with event: NSEvent) {
        Glide.alpha(addColumn, to: 0)
    }

    @objc private func askColumn() {
        if let window { columnMenu.add(in: window) }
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
        let drag = TaskDrag(store: store, editors: columnViews.map { ($0.column, $0.editor) })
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

    func layoutColumns(width: CGFloat, height: CGFloat) {
        lastHeader = NSRect(
            x: CGFloat(columnViews.count - 1) * width, y: 0,
            width: width, height: Layout.columnHeaderHeight
        )
        updateTrackingAreas()
        for (index, view) in columnViews.enumerated() {
            let frame = CGRect(
                x: CGFloat(index) * width,
                y: 0,
                width: width,
                height: height
            )
            if view.frame != frame { view.frame = frame }
        }
        // The «+» stands right after the last column's title.
        if let last = columnViews.last {
            last.layoutSubtreeIfNeeded()
            addColumn.frame = NSRect(
                x: last.frame.minX + last.titleEnd + 6,
                y: (Layout.columnHeaderHeight - 24) / 2, width: 24, height: 24
            )
        }
        needsDisplay = true
    }

    // CUSTOM-VIEW: column separators. AppKit has no vertical rule control and
    // these two hairlines are exactly the mock's geometry (`divider`).
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Header divider: 1 px `divider` under the 52 pt column headers.
        Palette.divider.setFill()
        NSRect(
            x: 0,
            y: Layout.columnHeaderHeight - Layout.divider / 2,
            width: bounds.width,
            height: Layout.divider
        ).fill()

        // Column dividers: 0.67 px between the columns only — no rule at the
        // board's outer edges (owner feedback 2026-12-12; the mock's tokens §4
        // list the three inner x's).
        let hairline = Layout.hairline
        let count = CGFloat(columnViews.count)
        for index in 1..<Int(count) {
            let x = CGFloat(index) * (bounds.width / count) - hairline / 2
            NSRect(
                x: x,
                y: Layout.columnHeaderHeight,
                width: hairline,
                height: bounds.height - Layout.columnHeaderHeight
            ).fill()
        }
    }
}

import AVKit
import AppKit
import SwiftUI
import Quartz
import YattFFIBindings
import CherryUI

/// Inspector content below the pane's own titlebar strip: the selected task
/// as an editable page: title, the note with its pictures, then subtasks.
///
/// The text is the column's own editor in page mode, so typing behaves the
/// same in both places.
final class DetailPaneView: NSView {
    private let contentStack = NSStackView()
    let scrollView = QuietScrollView()
    private var page: PageEditorHost?
    private var body: PageBodyHost?
    /// Shown while no task is open: how to open one.
    let emptyHint: NSView = {
        func line(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: Typography.taskSize)
            label.textColor = Palette.textSecondary
            return label
        }
        let first = NSStackView(views: [KeycapView("⌥"), line("+"), line(L10n.Detail.hintClick)])
        first.spacing = 6
        let stack = NSStackView(views: [first, line(L10n.Detail.hintOpen)])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()
    /// How far into the titlebar's strip the page starts.
    var topTrim: CGFloat = 10
    /// The room the floating timer takes at the foot: the page scrolls clear
    /// of it, so it never covers the last subtask.
    var bottomRoom: CGFloat = 0
    /// The page's margin at the sides: a note window stands it under its
    /// lights (owner 2026-12-14).
    var sideInset = Layout.paneContentX {
        didSet {
            for side in sides { side.constant = -2 * (sideInset - ColumnTextView.pageEdge) }
        }
    }
    private var sides: [NSLayoutConstraint] = []
    /// From the signs' left edge to the big checkbox, to the title and to the
    /// words. A note window takes them from its lights (owner 2026-12-22); the
    /// side pane keeps the same (owner 2026-12-23). Set before the page is shown.
    var boxLead = Layout.paneBoxLead
    var titleStep: CGFloat? = Layout.paneTitleStep
    var textStep = Layout.paneTextStep
    /// How far under the pane's top the header's line runs: a note window's
    /// page fills it to the edge, the side pane's starts at that line.
    var headLine: CGFloat = 0
    /// The side pane's page stands at its left, not in its middle.
    var bleeds = false {
        didSet {
            centred?.isActive = !bleeds
            pinnedLeft?.isActive = bleeds
        }
    }
    private var centred: NSLayoutConstraint?
    private var pinnedLeft: NSLayoutConstraint?
    private let topFade = CAGradientLayer()

    private let pinned = PinnedCheck()
    private let tear = TearLine()
    private static let checkSide = Layout.checkboxSize + 2 * PinnedCheck.margin
    /// Where the box's row starts; a note window's starts after its lights.
    var barLead: CGFloat?
    /// The main window's bar has a folded header of its own: told the task's
    /// state and title once the page's own head has scrolled away, `nil` at rest.
    var barCheck: ((Bool?, String?) -> Void)?

    func tickTitle() {
        page?.editor.tickTitle()
        placeCheck()
    }
    /// Where the task's checkbox stands in the bar.
    private var boxX: CGFloat { barLead ?? sideInset - PinnedCheck.margin }
    var barEnd: CGFloat { boxX + Self.checkSide }
    var onScrolled: (() -> Void)?

    /// The title, all of it, has gone up under a header `height` tall.
    func titleGone(under height: CGFloat) -> Bool {
        guard let editor = page?.editor else { return false }
        let foot = NSPoint(x: 0, y: editor.textContainerOrigin.y + editor.titleHeight)
        return editor.convert(foot, to: self).y > bounds.maxY - height
    }

    @objc private func scrolledPage() {
        placeCheck()
        placePill()
        fadeHead()
        placeTear()
        onScrolled?()
    }

    /// How far the page has gone up from its rest.
    private var scrolled: CGFloat {
        scrollView.contentView.bounds.minY + scrollView.contentInsets.top
    }

    /// Where the stuck checkbox's middle stands: level with the pane's
    /// buttons, as the traffic lights are (owner 2026-12-19: «выше»).
    private var stickMid: CGFloat {
        // In the main window the lights move about with the system's bar.
        if let window, window.contentView !== self,
           let head = window.contentView {
            return convert(NSPoint(x: 0, y: head.frame.height - Layout.titlebarHeight / 2), from: nil).y
        }
        guard let light = window?.standardWindowButton(.closeButton) else {
            return bounds.maxY - safeAreaInsets.top / 2
        }
        return convert(light.bounds, from: light).midY
    }

    /// The page's big box scrolls away; once the title has gone under the
    /// bar, the small box appears there with the folded title (owner
    /// 2026-12-21).
    private func placeCheck() {
        guard let editor = page?.editor, editor.titleCheckRect() != nil else {
            pinned.isHidden = true
            barCheck?(nil, nil)
            return
        }
        // The main window's page starts below the bar and melts inside it.
        let stuck = titleGone(under: headLine)
        if let barCheck {
            pinned.isHidden = true
            barCheck(stuck ? editor.titleDone : nil, stuck ? editor.pageTitle : nil)
            return
        }
        let side = Self.checkSide
        pinned.editor = editor
        pinned.isHidden = !stuck
        pinned.frame = NSRect(x: boxX, y: stickMid - side / 2, width: side, height: side)
        pinned.dress()
    }

    /// The page is cut at the header's line, with no fade above it (owner
    /// 2026-12-23), and melts at its foot as the board's columns do.
    private func fadeHead() {
        guard scrollView.bounds.height > headLine + FootMelt.height else {
            scrollView.layer?.mask = nil
            return
        }
        scrollView.wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topFade.frame = scrollView.bounds
        // The scroll view is flipped: 0 is its head.
        topFade.startPoint = CGPoint(x: 0.5, y: 0)
        topFade.endPoint = CGPoint(x: 0.5, y: 1)
        let height = scrollView.bounds.height
        let line = headLine / height
        let foot = FootMelt.stops(room: height, left: scrollView.scrollLeft)
        topFade.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.black.cgColor] + foot.map(\.color)
        topFade.locations = ([0, line, line] + foot.map { max($0.place, line) }).map { NSNumber(value: Double($0)) }
        scrollView.layer?.mask = topFade
        CATransaction.commit()
    }

    /// The dotted line stands at the header's line once the title has gone
    /// under it, and stays.
    private func placeTear() {
        let gone = titleGone(under: headLine)
        tear.frame = NSRect(x: 0, y: bounds.maxY - headLine - TearLine.height, width: bounds.width, height: TearLine.height)
        tear.needsDisplay = true
        tear.isHidden = !gone
    }

    /// The way to the task shown now.
    private var trail: [String] = []
    private var lastPath: [String] = []

    private var shownProps: (props: TaskProps, host: NSHostingView<TaskPropsView>, taskId: String)?
    /// The parent named among the properties was clicked.
    var onOpenTask: ((String) -> Void)?

    /// The task's properties under its title. The hosting view is kept while
    /// nothing changed, so its open menu or calendar survives a refresh.
    func refreshProps() {
        guard let editor = page?.editor, let taskId = editor.pageTaskId, let store = propsStore,
              let props = TaskProps.make(taskId: taskId, store: store)
        else { return }
        if let shown = shownProps, shown.taskId == taskId, editor.props === shown.host {
            if shown.props != props {
                shown.host.rootView = propsView(props, taskId: taskId, store: store)
                shownProps = (props, shown.host, taskId)
            }
            glideProps(editor, to: props.height)
        } else {
            Glide.stop(self, "props")
            propsGoal = props.height
            let host = NSHostingView(rootView: propsView(props, taskId: taskId, store: store))
            // Its room is the page's to give.
            host.sizingOptions = []
            editor.propsHeight = props.height
            editor.props = host
            shownProps = (props, host, taskId)
        }
    }

    /// Folded, hidden or shown elsewhere: the room follows.
    @objc private func propsMoved() { refreshProps() }

    /// The note and the list below ride on the properties' foot.
    private func glideProps(_ editor: ColumnTextView, to height: CGFloat) {
        guard propsGoal != height || editor.propsHeight != height && !Glide.isMoving(self, "props") else { return }
        propsGoal = height
        let set = { [weak self, weak editor] (value: CGFloat) in
            guard let self, let editor, editor === page?.editor else { return }
            editor.propsHeight = value
            page?.needsLayout = true
            layoutSubtreeIfNeeded()
        }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return set(height) }
        Glide.value(
            self, "props", from: editor.propsHeight, to: height, law: PointSpring(spring: Motion.slow.eased),
            apply: set, done: { set(height) }
        )
    }

    private var propsGoal: CGFloat?
    private weak var propsStore: BoardStore?

    private func propsView(_ props: TaskProps, taskId: String, store: BoardStore) -> TaskPropsView {
        func send(_ command: (String) -> Command) {
            guard let id = Self.rowId(store, taskId) else { return }
            page?.editor.flushPendingRename()
            do { try store.dispatch([command(id)]) } catch { NSSound.beep() }
        }
        return TaskPropsView(
            props: props,
            titleStep: titleStep ?? textStep,
            move: { column in send { .move(ids: [$0], to: column, after: nil) } },
            setDue: { date in send { .setDue(id: $0, due: date.map(TaskProps.day.string(from:))) } },
            openParent: { [weak self] id in
                self?.openTask(id)
            },
            export: {
                guard let id = Self.rowId(store, taskId),
                      let markdown = store.core.taskMarkdown(id: id, withIds: false) else { return NSSound.beep() }
                Self.save(markdown)
            }
        )
    }

    /// The way to a task from the top of its tree, itself last.
    /// Writes the note where the person points, named after its title.
    private static func save(_ markdown: String) {
        let title = markdown.prefix { $0 != "\n" }.dropFirst(2)
            .components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (title.isEmpty ? L10n.Props.untitled : String(title.prefix(80))) + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try markdown.write(to: url, atomically: true, encoding: .utf8) } catch { NSSound.beep() }
    }

    private static func path(_ id: String?, _ store: BoardStore?) -> [String] {
        guard let id, let store else { return [] }
        for column in ColumnId.all {
            let rows = store.snapshot(column)
            var row = rows.first { $0.taskId == id }
            var path: [String] = []
            while let at = row {
                path.insert(at.taskId, at: 0)
                row = rows.first { $0.id == at.parent }
            }
            if !path.isEmpty { return path }
        }
        return []
    }

    func hitHead(_ point: NSPoint, from view: NSView) -> NSView? {
        let here = convert(point, from: view)
        return [pinned].lazy.compactMap { $0.isHidden ? nil : $0.hitTest(here) }.first
    }

    /// Back is to the parent, forward to the subtask left.
    private var parentId: String? { lastPath.dropLast().last }
    private var aheadId: String? {
        trail.count > lastPath.count && trail.starts(with: lastPath) ? trail[lastPath.count] : nil
    }

    // MARK: - The neighbours

    /// Told where the open task stands, `nil` with nothing open.
    var onPlace: ((PanePlace?) -> Void)?
    var onWidth: ((CGFloat) -> Void)?
    /// The tasks of the open one's own level, itself among them.
    private var level: [String] = []
    /// The way a chevron is taking the page.
    private var stepping = 0

    /// To the task `by` places down its own level.
    func step(_ by: Int) {
        guard let id = page?.editor.pageTaskId, let at = level.firstIndex(of: id),
              level.indices.contains(at + by)
        else { return }
        stepping = by
        openTask(level[at + by])
        stepping = 0
    }

    private func place(taskId: String, column: ColumnId, store: BoardStore) {
        let rows = store.snapshot(column)
        guard let row = rows.first(where: { $0.taskId == taskId }),
              let info = store.spaces.lazy.flatMap(\.columns).first(where: { $0.id == column })
        else {
            level = []
            onPlace?(nil)
            return
        }
        level = rows.filter { $0.parent == row.parent }.map(\.taskId)
        onPlace?(PanePlace(
            icon: info.icon, column: info.name,
            index: level.firstIndex(of: taskId) ?? 0, count: level.count
        ))
    }

    // MARK: - The subtasks, folded and not

    private let pill = SubtasksPill()
    /// 1 with the subtasks folded into the pill, 0 with them on the page.
    /// Where this page keeps its fold. Set before the page is shown.
    var foldKey = SubtasksFold.key {
        didSet {
            foldPart = UserDefaults.standard.bool(forKey: foldKey) ? 1 : 0
            foldTarget = foldPart
        }
    }
    private var foldPart: CGFloat = SubtasksFold.isOn ? 1 : 0
    private var foldTarget: CGFloat = SubtasksFold.isOn ? 1 : 0
    private var knobFlight: (from: CGFloat, to: CGFloat) = (0, 0)
    private var folding = false
    /// The flight under way: where it began, and the page's scroll at both ends.
    private var flight = (part: CGFloat(0), from: CGFloat(0), to: CGFloat(0))

    /// At the pane's foot, its middle level with the timer's.
    private func pillAfloat() -> NSRect {
        NSRect(
            x: Layout.toolbarSpacing, y: (Layout.columnFooterHeight - SubtasksPill.height) / 2,
            width: pill.width(lift: 1), height: SubtasksPill.height
        )
    }

    /// Over the list's heading, its words on the page's edge.
    private func pillAtRest(_ editor: ColumnTextView) -> NSRect {
        let line = editor.subtasksLine
        return NSRect(
            x: line.minX - SubtasksPill.pad, y: line.midY - SubtasksPill.height / 2,
            width: pill.width(lift: 0), height: SubtasksPill.height
        )
    }

    func placePill() {
        guard let editor = page?.editor, !editor.rows.isEmpty else {
            pill.isHidden = true
            return
        }
        pill.isHidden = false
        let count = editor.subtaskCount
        pill.show(done: count.done, all: count.all, folded: foldTarget > 0)
        if folding { return }
        pill.lift = foldPart
        if foldPart > 0 {
            if pill.superview !== self { addSubview(pill) }
            let frame = pillAfloat()
            if pill.frame != frame { pill.frame = frame }
        } else {
            // On the page it scrolls, melts and is clicked as the page's own.
            if pill.superview !== editor { editor.addSubview(pill) }
            let frame = pillAtRest(editor)
            if pill.frame != frame { pill.frame = frame }
        }
    }

    /// The pill lies down into the page as the list's heading and the list
    /// unrolls from under it; folding goes the same way back.
    func fold(_ on: Bool, animated: Bool = true) {
        let target: CGFloat = on ? 1 : 0
        guard target != foldTarget else { return }
        foldTarget = target
        guard let editor = page?.editor else {
            foldPart = target
            return
        }
        if on, window?.firstResponder === editor, editor.caretRow ?? 0 > 0 { window?.makeFirstResponder(nil) }
        let before = scrollLength()
        editor.fold(false)
        page?.needsLayout = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            folding = false
            Glide.stop(self, "fold")
            landFold()
            return
        }
        // Lifted off the page where it lies.
        if pill.superview !== self {
            let frame = convert(pill.bounds, from: pill)
            addSubview(pill)
            pill.frame = frame
        }
        folding = true
        let scroll = scrollView.contentView.bounds.minY
        flight = (foldPart, scroll, foldScroll(editor, on: on, from: scroll))
        let after = scrollLength()
        knobFlight = (before, on ? after - editor.frame.height + editor.foldedHeight : after)
        Glide.value(
            self, "fold", from: foldPart, to: target, law: Motion.slow.bouncy1,
            apply: { [weak self] in self?.passFold($0) }, done: { [weak self] in self?.landFold() }
        )
    }

    private func passFold(_ part: CGFloat) {
        guard folding, let editor = page?.editor else { return }
        foldPart = part
        let way = foldTarget - flight.part
        let gone = abs(way) < 0.001 ? 1 : min(max((part - flight.part) / way, 0), 1)
        let scroll = flight.from + (flight.to - flight.from) * gone
        let clip = scrollView.contentView
        if abs(clip.bounds.minY - scroll) > 0.1 {
            clip.scroll(to: NSPoint(x: 0, y: scroll))
            scrollView.reflectScrolledClipView(clip)
        }
        let down = convert(pillAtRest(editor), from: editor), up = pillAfloat()
        placeKnob(gone)
        pill.lift = part
        pill.frame = NSRect(
            x: down.minX + (up.minX - down.minX) * part, y: down.minY + (up.minY - down.minY) * part,
            width: pill.width(lift: part), height: SubtasksPill.height
        )
        // The rule and the «+» come up only as the pill lies down between them.
        editor.reveal(below: editor.convert(pill.bounds, from: pill).maxY - 8, rest: 1 - part * 5)
    }

    private func landFold() {
        folding = false
        foldPart = foldTarget
        page?.editor.endReveal()
        page?.editor.fold(foldTarget > 0)
        page?.needsLayout = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        placePill()
    }

    /// All there is to scroll over, as the scroller counts it.
    private func scrollLength() -> CGFloat {
        (scrollView.documentView?.frame.height ?? 0) + scrollView.contentInsets.top + scrollView.contentInsets.bottom
    }

    /// The page takes its new length at one stroke; the scroller's knob goes
    /// there along with the fold (owner 2026-12-23: it twitched).
    private func placeKnob(_ gone: CGFloat) {
        let clip = scrollView.contentView
        let length = knobFlight.from + (knobFlight.to - knobFlight.from) * gone
        guard let scroller = scrollView.verticalScroller, length > clip.bounds.height else { return }
        scroller.knobProportion = clip.bounds.height / length
        scroller.doubleValue = (clip.bounds.minY + scrollView.contentInsets.top) / (length - clip.bounds.height)
    }

    /// Where the page must stand at the end: unfolded, with the heading and a
    /// good part of the list in sight; folded, no lower than its shorter self.
    private func foldScroll(_ editor: ColumnTextView, on: Bool, from: CGFloat) -> CGFloat {
        guard let document = scrollView.documentView else { return from }
        let height = scrollView.contentView.bounds.height
        let top = -scrollView.contentInsets.top
        let sheet = editor.convert(editor.bounds, to: document)
        if on {
            let end = sheet.minY + editor.foldedHeight + (document.frame.height - sheet.maxY)
            return min(from, max(top, end + scrollView.contentInsets.bottom - height))
        }
        let head = editor.convert(editor.subtasksLine, to: document).minY
        let sight = height - scrollView.contentInsets.top - scrollView.contentInsets.bottom
        let foot = min(sheet.maxY, head + sight * 0.6) + scrollView.contentInsets.bottom
        let last = max(top, document.frame.height + scrollView.contentInsets.bottom - height)
        return min(max(from, foot - height), last)
    }

    func press(fold on: Bool) {
        UserDefaults.standard.set(on, forKey: foldKey)
        fold(on)
    }

    func canTurn(forward: Bool) -> Bool {
        (forward ? aheadId : parentId) != nil
    }

    func turn(forward: Bool) {
        if let to = forward ? aheadId : parentId { openTask(to) }
    }

    private func openTask(_ id: String) {
        if let open = onOpenTask { open(id) } else {
            NotificationCenter.default.post(name: NoteWindows.open, object: id)
        }
    }

    /// A click under the text goes on writing at its end.
    override func mouseDown(with event: NSEvent) {
        guard let text = bodyEditor, pageEditor?.rows.count ?? 0 <= 1,
              text.convert(event.locationInWindow, from: nil).y > text.bounds.maxY
        else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
    }

    /// ⌘↩ anywhere in a line of the note starts the next one.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘[ and ⌘], by the keys themselves so every layout has them.
        if event.keyCode == 33 || event.keyCode == 30, !isHiddenOrHasHiddenAncestor, bounds.width > 1,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           canTurn(forward: event.keyCode == 30) {
            turn(forward: event.keyCode == 30)
            return true
        }
        if event.keyCode == 36, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           let text = bodyEditor, window?.firstResponder === text
        {
            text.nextLine()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Esc in the page: the caret goes back to the board.
    var onEscape: (() -> Void)?
    /// A checkbox of the page was clicked: the board glides the task.
    var onTick: ((String, () -> Void) -> Void)?

    fileprivate static func rowId(_ store: BoardStore, _ taskId: String) -> String? {
        ColumnId.all.lazy.compactMap { store.snapshot($0).first { $0.taskId == taskId }?.id }.first
    }

    /// The page starts a little inside the titlebar's strip, so its big
    /// checkbox stands level with the column headers.
    override func layout() {
        let top = max(safeAreaInsets.top - topTrim, 0)
        if scrollView.contentInsets.top != top {
            let atTop = scrollView.contentView.bounds.minY <= -scrollView.contentInsets.top + 0.5
            scrollView.contentInsets.top = top
            if atTop { scrollView.contentView.scroll(to: NSPoint(x: 0, y: -top)) }
        }
        // A note window has no timer: its foot is kept clear for the pill alone.
        let foot = max(bottomRoom, foldTarget > 0 ? Layout.columnFooterHeight : 0)
        if scrollView.contentInsets.bottom != foot {
            scrollView.contentInsets.bottom = foot
        }
        super.layout()
        onWidth?(bounds.width)
        placeCheck()
        placePill()
        fadeHead()
        placeTear()
    }

    private func scrollToTop() {
        layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16

        // The content scrolls: a tall image must never stretch the pane's
        // required height and, through it, the window.
        scrollView.drawsBackground = false
        // The page runs under the toolbar, inset by the system, so that the
        // system's soft scroll edge can blur it there.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document
        addSubview(scrollView)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)
        addSubview(emptyHint)
        pinned.isHidden = true
        addSubview(pinned)
        tear.isHidden = true
        addSubview(tear)
        pill.press = { [weak self] in
            guard let self else { return }
            press(fold: foldTarget == 0)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(propsMoved), name: PropsLayout.changed, object: nil
        )
        // Placed again whenever the page scrolls or takes a new size.
        scrollView.contentView.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, scrollView.contentView as NSView),
                               (NSView.frameDidChangeNotification, document)] {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolledPage), name: name, object: object)
        }
        // As wide as the pane allows, up to the cap.
        let fill = contentStack.widthAnchor.constraint(
            equalTo: document.widthAnchor, constant: -2 * (Layout.paneContentX - ColumnTextView.pageEdge)
        )
        // Below the window's own "stay put" (500) and the split's hold on its
        // panes (250), or the window, or a dragged pane, would shrink to the cap.
        fill.priority = NSLayoutConstraint.Priority(240)
        let cap = contentStack.widthAnchor.constraint(
            lessThanOrEqualTo: document.widthAnchor, constant: -2 * (Layout.paneContentX - ColumnTextView.pageEdge)
        )
        sides = [fill, cap]
        contentStack.topAnchor.constraint(equalTo: document.topAnchor).isActive = true
        centred = contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor)
        pinnedLeft = contentStack.leadingAnchor.constraint(
            equalTo: document.leadingAnchor, constant: Layout.paneContentX - ColumnTextView.pageEdge
        )
        centred?.isActive = !bleeds
        pinnedLeft?.isActive = bleeds
        NSLayoutConstraint.activate([
            emptyHint.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.paneContentX),
            emptyHint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Layout.paneContentX),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            // Right under the titlebar, which the scroll view's own inset
            // already clears (owner 2026-12-13: it sat too low).
            contentStack.widthAnchor.constraint(
                lessThanOrEqualToConstant: Layout.paneContentMaxWidth + 2 * ColumnTextView.pageEdge
            ),
            cap,
            fill,
            contentStack.bottomAnchor.constraint(
                equalTo: document.bottomAnchor, constant: -Layout.paneContentTop
            ),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the page of a task with its pictures; `nil` empties the pane.
    /// The editor outlives refreshes of the same task, so the caret stays.
    func show(taskId: String?, column: ColumnId, store: BoardStore?) {
        let old = page?.editor.pageTaskId
        let sameTask = old == taskId
        let new = Self.path(taskId, store)
        if !sameTask {
            // Deeper to the left, back to the right.
            let before = lastPath, after = new
            if stepping != 0 { push(CGFloat(stepping), sideways: false) }
            else if !before.isEmpty, after.starts(with: before) { push(1) }
            else if !after.isEmpty, before.starts(with: after) { push(-1) }
        }
        if !sameTask {
            endFind()
            body?.text.closeVideos()
            body?.text.flush()
        }
        contentStack.arrangedSubviews.filter { !sameTask || $0 !== page }.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if !sameTask {
            page?.editor.flushPendingRename()
            page = nil
            body = nil
        }
        emptyHint.isHidden = taskId != nil && store != nil
        guard let taskId, let store else {
            page = nil
            body = nil
            lastPath = []
            level = []
            onPlace?(nil)
            placeCheck()
            placePill()
            return
        }
        let host = page ?? PageEditorHost(
            editor: ColumnTextView(column: column, store: store, pageTaskId: taskId)
        )
        page = host
        host.editor.textStep = textStep
        host.editor.titleStep = titleStep
        host.editor.boxLead = boxLead
        if host.superview == nil {
            contentStack.insertArrangedSubview(host, at: 0)
            host.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        propsStore = store
        host.editor.onUnfold = { [weak self] in self?.press(fold: false) }
        if !sameTask {
            folding = false
            Glide.stop(self, "fold")
            foldPart = foldTarget
            host.editor.fold(foldTarget > 0)
        }
        refreshProps()
        host.reload()
        place(taskId: taskId, column: column, store: store)
        host.editor.onOpenRow = { [weak self] id in self?.openTask(id) }
        // The way walked down is kept, to step forward along it again; a
        // task taken out of it is dropped.
        if !trail.starts(with: new) { trail = new }
        if trail.count > new.count, Self.path(trail[new.count], store) != Array(trail.prefix(new.count + 1)) {
            trail = new
        }
        lastPath = new
        placeCheck()
        // The page body (text with pictures), between title and subtasks.
        let bodyHost = body ?? PageBodyHost(store: store, taskId: taskId)
        body = bodyHost
        bodyHost.text.textStep = textStep
        host.note = bodyHost
        bodyHost.reload()
        host.editor.onMoveDownPastEnd = { [weak bodyHost] x in
            guard let text = bodyHost?.text else { return }
            text.window?.makeFirstResponder(text)
            text.placeCaret(windowX: x, lastLine: false)
        }
        host.editor.onMoveUpIntoNote = { [weak bodyHost] x in
            guard let text = bodyHost?.text else { return }
            text.window?.makeFirstResponder(text)
            text.placeCaret(windowX: x, lastLine: true)
        }
        bodyHost.text.onMoveDownPastEnd = { [weak host] x in
            guard let editor = host?.editor, editor.rows.count > 1 else { return false }
            editor.window?.makeFirstResponder(editor)
            editor.placeCaretInFirstSubtask(windowX: x)
            return true
        }
        bodyHost.text.onMoveUpPastStart = { [weak host] x in
            guard let editor = host?.editor else { return }
            editor.window?.makeFirstResponder(editor)
            editor.placeCaret(windowX: x, lastLine: true)
        }
        bodyHost.text.onMergeUp = { [weak host] words, rest in
            guard let editor = host?.editor else { return }
            editor.window?.makeFirstResponder(editor)
            editor.flushPendingRename()
            let end = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: end, length: 0))
            guard let rest, let row = editor.fetchRows().first(where: { $0.taskId == taskId }) else { return }
            do {
                try store.dispatch([.mergeUp(id: row.id, title: row.title + words, items: rest)])
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
            editor.setSelectedRange(NSRange(location: end, length: 0))
        }

        host.editor.onEscape = { [weak self] in self?.escape() }
        host.editor.onTick = { [weak self] taskId, change in
            guard let onTick = self?.onTick else { return change() }
            onTick(taskId, change)
        }
        bodyHost.text.onEscape = { [weak self] in self?.escape() }
        if !sameTask { scrollToTop() }
        layoutSubtreeIfNeeded()
        scrolledPage()
    }

    /// The pages move side by side and fade on the way, deeper from the right and back from the left (owner 2026-12-20,
    /// Radian's settings). Called before the page changes.
    private func push(_ way: CGFloat, sideways: Bool = true) {
        guard way != 0, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        scrollView.wantsLayer = true
        // The system holds the old page's picture: drawn by hand, its
        // SwiftUI rows take the wrong inks.
        let turn = CATransition()
        turn.type = .push
        turn.subtype = sideways ? (way > 0 ? .fromRight : .fromLeft) : (way > 0 ? .fromBottom : .fromTop)
        turn.duration = Motion.Time.normal
        turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        scrollView.layer?.add(turn, forKey: "pageTurn")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Motion.Time.normal
        scrollView.layer?.add(fade, forKey: "pageFade")
        if !sideways { veilHead() }
    }

    /// Pages that pass up or down melt short of the bar's words.
    private func veilHead() {
        let veil = CAGradientLayer()
        let top = bleeds ? 0 : Layout.titlebarHeight - 8
        veil.frame = bounds
        veil.startPoint = CGPoint(x: 0.5, y: 1)
        veil.endPoint = CGPoint(x: 0.5, y: 0)
        veil.colors = [CGColor.clear, CGColor.black]
        let height = max(bounds.height, 1)
        veil.locations = [NSNumber(value: Double(top / height)), NSNumber(value: Double((top + 16) / height))]
        layer?.mask = veil
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.Time.normal) { [weak self, weak veil] in
            if let self, layer?.mask === veil { layer?.mask = nil }
        }
    }

    /// The page editor, for tests.
    var pageEditor: ColumnTextView? { page?.editor }
    var bodyEditor: PageBodyTextView? { body?.text }

    // MARK: - ⌘P's capsule

    private(set) var finder: NoteFind?

    /// The capsule stands at the middle of the whole window's foot; `from` is
    /// the palette's plate on screen, which it shrinks out of.
    @discardableResult
    func startFind(_ query: String, from: NSRect? = nil) -> NoteFind? {
        endFind()
        guard let text = body?.text, let host = window?.contentView?.superview else { return nil }
        let view = NoteFind(text: text, query: query)
        view.onClose = { [weak self] _ in
            self?.endFind()
            self?.window?.makeFirstResponder(self?.body?.text)
        }
        view.stand(in: host, from: from)
        finder = view
        return view
    }

    /// Esc in the page: the capsule first, then what the page does with it.
    private func escape() {
        if let finder { return finder.shut() }
        onEscape?()
    }

    func endFind() {
        body?.text.find = nil
        finder?.removeFromSuperview()
        finder = nil
    }
}

/// A title too long for its room melts away at the end instead of «…».
final class FadingLabel: NSTextField {
    private static let fade: CGFloat = 32

    override var stringValue: String {
        didSet { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard intrinsicContentSize.width > bounds.width + 0.5, bounds.width > Self.fade else {
            layer?.mask = nil
            return
        }
        let mask = CAGradientLayer()
        mask.frame = bounds
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: Double(1 - Self.fade / bounds.width)), 1]
        layer?.mask = mask
    }
}

/// The folded task header once the page title has scrolled away: the small
/// board-sized box with the title directly beside it, as the note windows
/// had before the bar took the box over (owner 2026-12-21).
final class FoldedTaskHeader: NSView {
    /// As wide as the narrowest pane allows before the pane's two buttons:
    /// 350 − the 8 pt edges and gaps − two 36 pt buttons. The last 10 pt are
    /// the system toolbar's own slack: without them the inspector tracking
    /// bar stops trailing the buttons at narrow pane widths and pushes them
    /// left (measured at 350…355 pt, owner screenshot 2026-12-22).
    static let width = Layout.paneMinWidth - 4 * Layout.toolbarSpacing - 2 * Layout.titlebarItemSize - 10
        - PaneStepper.width - Layout.toolbarSpacing
    static let checkSide = Layout.checkboxSize + 2 * PinnedCheck.margin
    /// Where the window's own row puts the header, from the pane's edge
    /// (owner 2026-12-25: the row is ours, the system's bar is empty).
    private static let itemX: CGFloat = Layout.toolbarSpacing
    /// Puts the small box on the page's own axis of signs (owner 2026-12-23).
    private static let lead = Layout.paneContentX + Layout.checkboxSize / 2 - checkSide / 2 - itemX
    /// The column's sign stands on the same axis as the box.
    private static let placeLead = lead + checkSide / 2 - PinnedCheck.margin - PlaceLabel.side / 2

    let check = PinnedCheck()
    let title = FadingLabel(labelWithString: "")
    /// The column's name, there while the page's own title is in sight.
    let place = PlaceLabel()
    /// The box and the title, which come in its stead.
    let fold = NSView()
    private var shown = false
    /// In a wider pane the words run on past the bar's item, whose own width
    /// must stay put.
    private lazy var room = fold.widthAnchor.constraint(equalToConstant: Self.width)

    func fit(pane width: CGFloat) {
        let wide = max(Self.width, Self.width + width - Layout.paneMinWidth)
        if room.constant != wide { room.constant = wide }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fold.translatesAutoresizingMaskIntoConstraints = false
        fold.alphaValue = 0
        fold.wantsLayer = true
        for view in [place, fold] {
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(
                    equalTo: leadingAnchor, constant: view === place ? Self.placeLead : 0
                ),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        title.font = .systemFont(ofSize: Typography.taskSize, weight: .semibold)
        title.textColor = Palette.textPrimary
        title.lineBreakMode = .byClipping
        title.maximumNumberOfLines = 1
        title.wantsLayer = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        check.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        fold.addSubview(check)
        fold.addSubview(title)
        NSLayoutConstraint.activate([
            room,
            place.widthAnchor.constraint(equalTo: fold.widthAnchor),
            check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.lead),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: Self.checkSide),
            check.heightAnchor.constraint(equalToConstant: Self.checkSide),
            title.leadingAnchor.constraint(equalTo: check.trailingAnchor),
            title.trailingAnchor.constraint(equalTo: fold.trailingAnchor),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Unseen, it takes no clicks: the bar drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

    func update(done: Bool?, title: String?) {
        if let title { self.title.stringValue = title }
        if let done { check.dress(done: done) }
        check.isEnabled = done != nil
        show(done != nil)
    }

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        Glide.alpha(fold, to: on ? 1 : 0, law: Motion.fast.eased)
        place.show(!on)
    }
}

/// The page's big checkbox, held at the head of the note.
// CUSTOM-VIEW: the same hand-drawn checkbox as in the text lines, which
// cannot stay put inside the scrolling text view.
/// The task's tick as the plain square box again (owner 2026-12-21: the
/// glass circle is out, the old checkbox of the board rows is back —
/// selectively, checkboxes only, the rest of the chrome untouched).
final class PinnedCheck: NSView, PointerZones {
    /// Room around the board-sized 16 pt box inside the bar's 28 pt place.
    static let margin: CGFloat = 6

    weak var editor: ColumnTextView?
    /// In the main window's bar, where no editor is at hand.
    var press: (() -> Void)?
    private var done = false

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// NSView carries no isEnabled of its own; the bar dims the box with it.
    var isEnabled = true

    /// The task's tick as the square wears it: filled with the mark, or bare.
    func dress() { dress(done: editor?.titleDone ?? false) }

    func dress(done: Bool) {
        self.done = done
        needsDisplay = true
        setAccessibilityValue(done ? 1 : 0)
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        if let editor {
            editor.drawTitleCheck(in: rect, view: self, context: context)
        } else {
            // The bar's own box: the state comes from `dress(done:)`.
            CheckboxView.drawEnlarged(
                in: rect, state: done ? .checked : .unchecked,
                flipped: true, appearance: effectiveAppearance, in: context
            )
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let press { return press() }
        editor?.tickTitle()
        needsDisplay = true
    }

    /// A checkbox that has not stuck yet is invisible, not a hidden button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0, isEnabled else { return nil }
        return super.hitTest(point)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func scrollWheel(with event: NSEvent) { editor?.enclosingScrollView?.scrollWheel(with: event) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? { .pointingHand }
}

/// The body of a task page: ordinary text with pictures inside it, as in a
/// markdown document. Saved after a short pause.
final class PageBodyTextView: NSTextView, NSTextLayoutManagerDelegate, PointerZones {
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        UpdateLock.allowsEdit() && super.shouldChangeText(in: range, replacementString: replacementString)
    }

    private var store: BoardStore?
    private var lit = ""
    private var taskId = ""
    /// From a sign to its words (see `DetailPaneView.textStep`).
    var textStep = Layout.paneTextStep
    private var timer: Timer?
    private let overlay = PictureOverlay()
    private var wiggle: Frames?
    /// Videos that were started, by block; the rest show a still.
    private var players: [String: NotePlayer] = [:]

    /// Brightness under the resize handle of a picture or a playing video.
    fileprivate func handleLuma(block: String, unit: CGRect, picture: NSImage?) -> CGFloat? {
        if let value = players[block]?.luma(unit: unit) { return value }
        guard let image = picture?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return ResizeHandle.luma(of: image, unit: unit)
    }
    private var tables: [String: TableView] = [:]
    var onMoveUpPastStart: ((_ x: CGFloat) -> Void)?
    /// ↓ on the last line; false when there is nothing below to go to.
    var onMoveDownPastEnd: ((_ x: CGFloat) -> Bool)?
    /// ⌫ at the head of the text: the first line goes to the row above.
    var onMergeUp: ((_ words: String, _ rest: [PageItem]?) -> Void)?
    var onEscape: (() -> Void)?

    /// The words the ⌘P capsule lights in this note, and the place it stands on.
    var find: (query: String, at: Int)? { didSet { needsDisplay = true } }

    static let textAttributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Typography.taskLineHeight
        paragraph.maximumLineHeight = Typography.taskLineHeight
        // One step between lines, with a marker or without: a line keeps its
        // height as it turns into an item (owner 2026-12-13).
        paragraph.paragraphSpacing = 8
        return [
            .font: NSFont.systemFont(ofSize: Typography.taskSize),
            .foregroundColor: Palette.textPrimary,
            .paragraphStyle: paragraph,
        ]
    }()

    /// A picture's line takes the picture's height, not the text's.
    private static func pictureText(_ picture: PictureAttachment) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 6
        paragraph.paragraphSpacingBefore = 6
        let text = NSMutableAttributedString(attachment: picture)
        text.addAttributes(
            [.font: NSFont.systemFont(ofSize: Typography.taskSize), .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: text.length)
        )
        return text
    }

    static func make(store: BoardStore, taskId: String) -> PageBodyTextView {
        let view = PageBodyTextView(usingTextLayoutManager: true)
        view.store = store
        view.taskId = taskId
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = false
        view.drawsBackground = false
        view.clipsToBounds = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.insertionPointColor = Palette.textPrimary
        view.typingAttributes = textAttributes
        view.textLayoutManager?.delegate = view
        view.isVerticallyResizable = false
        view.minSize = .zero
        view.overlay.owner = view
        view.addSubview(view.overlay)
        view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
        NotificationCenter.default.addObserver(
            view, selector: #selector(linkArrived), name: LinkMeta.arrived, object: nil
        )
        return view
    }

    /// Every picture with the rectangle of the room its line reserved.
    fileprivate func pictureFrames() -> [(Int, PictureAttachment, NSRect)] {
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return [] }
        manager.ensureLayout(for: manager.documentRange)
        return pictures.compactMap { location, attachment in
            guard let at = content.location(content.documentRange.location, offsetBy: location),
                  let fragment = manager.textLayoutFragment(for: at),
                  let line = fragment.textLineFragments.first
            else { return nil }
            let size = attachment.size(forWidth: bounds.width)
            let rect = NSRect(
                x: textContainerOrigin.x,
                y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY,
                width: size.width, height: size.height
            )
            return (location, attachment, rect)
        }
    }

    /// The cursor stands right against a picture or a video, before or after
    /// it: it is shown by the block's ring instead of a caret the height of
    /// the picture (owner 2026-12-23).
    fileprivate func caretTouchesPicture() -> Bool {
        let range = selectedRange()
        return pictures.contains {
            NSLocationInRange($0.location, range) || (range.length == 0 && range.location == $0.location + 1)
        }
    }

    /// TextKit 2 draws the caret as a system indicator view, which the old
    /// `drawInsertionPoint` never reaches: its colour is what we can set.
    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        let color = caretTouchesPicture() ? NSColor.clear : Palette.textPrimary
        if insertionPointColor != color { insertionPointColor = color }
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
    }

    fileprivate func redrawPictures() {
        overlay.frame = bounds
        overlay.needsDisplay = true
        placePlayers()
        overlay.placeButtons(
            pictureFrames().compactMap { $0.1.isVideo && players[$0.1.blockId] == nil ? ($0.1, $0.2) : nil }
        )
        placeTables()
        let range = selectedRange()
        let shaking = window?.firstResponder === self
            && pictures.contains { NSLocationInRange($0.location, range) }
        if shaking, wiggle == nil {
            wiggle = Frames(rate: 60) { [weak self] in self?.overlay.needsDisplay = true }
        } else if !shaking {
            wiggle?.stop()
            wiggle = nil
        }
    }

    /// Stays above the views TextKit adds lazily.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        SoftSelection.hush(self)
        if subview !== overlay, overlay.superview === self {
            addSubview(overlay, positioned: .above, relativeTo: nil)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        redrawPictures()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        needsDisplay = true
        DispatchQueue.main.async { [weak self] in self?.redrawPictures() }
        return ok
    }

    /// A marker is not a word to wrap after: a long word starts beside it and
    /// breaks by characters, instead of dropping to the next line.
    nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        shouldBreakLineBefore location: any NSTextLocation,
        hyphenating: Bool
    ) -> Bool {
        guard let content = textLayoutManager.textContentManager else { return true }
        let at = content.offset(from: content.documentRange.location, to: location)
        return MainActor.assumeIsolated {
            guard let textStorage, at >= 0, at <= textStorage.length else { return true }
            let start = (textStorage.string as NSString).lineRange(for: NSRange(location: at, length: 0)).location
            guard let marker = PageLists.marker(textStorage, at: start) else { return true }
            return at - start > marker.length
        }
    }

    /// Glyphs centred in their line, as in the column; a picture's line is
    /// left alone.
    nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        var hasPicture = false
        if let text = (textElement as? NSTextParagraph)?.attributedString {
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if value is HeldBlock { hasPicture = true }
            }
        }
        return hasPicture
            ? NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
            : CenteredTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }

    /// The task's row now: its section id changes when the task moves.
    fileprivate var rowId: String? {
        store.flatMap { DetailPaneView.rowId($0, taskId) }
    }

    private var blocks: [PageBlock] {
        guard let rowId, let store else { return [] }
        return store.core.page(id: rowId).filter { $0.kind == "paragraph" || Self.isHeld($0.kind) }
    }

    private static func isMedia(_ kind: String) -> Bool { kind == "image" || kind == "video" }
    private static func isHeld(_ kind: String) -> Bool { isMedia(kind) || kind == "table" }

    // MARK: - Page <-> text

    /// The stored blocks as one text: every block on its own lines, a picture
    /// as an attachment character.
    private static func render(_ blocks: [PageBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: textAttributes)) }
            if isMedia(block.kind) {
                result.append(pictureText(PictureAttachment(block: block)))
            } else if block.kind == "table" {
                result.append(tableText(block))
            } else {
                result.append(PageLists.shown(block.text, attributes: textAttributes))
            }
        }
        if let last = blocks.last, isHeld(last.kind) {
            result.append(NSAttributedString(string: "\n", attributes: textAttributes))
        }
        return result
    }

    /// There is always a line to write on under a picture or a table.
    private func ensureTail() {
        guard let textStorage, textStorage.length > 0,
              textStorage.attribute(.attachment, at: textStorage.length - 1, effectiveRange: nil) is HeldBlock
        else { return }
        let selection = selectedRange()
        textStorage.append(NSAttributedString(string: "\n", attributes: Self.textAttributes))
        setSelectedRange(selection)
    }

    private var pictures: [(location: Int, picture: PictureAttachment)] {
        guard let textStorage else { return [] }
        var found: [(Int, PictureAttachment)] = []
        textStorage.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: textStorage.length)
        ) { value, range, _ in
            if let picture = value as? PictureAttachment { found.append((range.location, picture)) }
        }
        return found
    }

    private var held: [(location: Int, block: HeldBlock)] {
        guard let textStorage else { return [] }
        var found: [(Int, HeldBlock)] = []
        textStorage.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: textStorage.length)
        ) { value, range, _ in
            if let block = value as? HeldBlock { found.append((range.location, block)) }
        }
        return found
    }

    /// Text typed against a picture goes to its own line.
    private func separatePictures() {
        guard let textStorage else { return }
        let newline = NSAttributedString(string: "\n", attributes: Self.textAttributes)
        for (location, _) in held.reversed() {
            let text = textStorage.string as NSString
            if location + 1 < text.length, text.character(at: location + 1) != 10 {
                textStorage.insert(newline, at: location + 1)
            }
            if location > 0, text.character(at: location - 1) != 10 {
                textStorage.insert(newline, at: location)
            }
        }
    }

    /// The text cut back into page items.
    private var items: [PageItem] {
        let text = string as NSString
        var result: [PageItem] = []
        var start = 0
        var afterPicture = false
        func paragraph(to end: Int, beforePicture: Bool) {
            var piece = text.substring(with: NSRange(location: start, length: end - start))
            // Nothing but the separator means there is no paragraph here.
            if piece.isEmpty || (afterPicture && beforePicture && piece == "\n") { return }
            if afterPicture, piece.hasPrefix("\n") { piece.removeFirst() }
            // The writing line kept under a last block is not stored empty.
            if afterPicture, !beforePicture, piece.isEmpty { return }
            if beforePicture, piece.hasSuffix("\n") { piece.removeLast() }
            let found = text.range(of: piece, options: [], range: NSRange(location: start, length: end - start))
            let source = piece.isEmpty || found.location == NSNotFound
                ? piece
                : textStorage.map { PageLists.markdown($0.attributedSubstring(from: found)) } ?? piece
            result.append(PageItem(block: "", text: source))
        }
        for (location, picture) in held {
            paragraph(to: location, beforePicture: true)
            result.append(PageItem(block: picture.blockId, text: ""))
            start = location + 1
            afterPicture = true
        }
        paragraph(to: text.length, beforePicture: false)
        return result
    }

    /// Takes the stored body, unless an edit is still waiting to be saved.
    func reload() {
        guard timer == nil, !hasMarkedText() else { return }
        let fresh = blocks
        let stored = fresh.map {
            Self.isHeld($0.kind) ? PageItem(block: $0.id, text: "") : PageItem(block: "", text: $0.text)
        }
        if items == stored {
            for (_, block) in held {
                guard let table = block as? TableAttachment,
                      let text = fresh.first(where: { $0.id == table.blockId })?.text,
                      text != table.markdown
                else { continue }
                table.markdown = text
                table.widths = TableMarkdown.widths(text)
                tables[table.blockId]?.load(text)
                resize(table, to: TableMarkdown.cells(text), force: true)
            }
            // Same text; a width may have changed (undo, the other window).
            for (location, picture) in pictures {
                guard let block = fresh.first(where: { $0.id == picture.blockId }),
                      CGFloat(block.width) != picture.target
                else { continue }
                picture.target = CGFloat(block.width)
                resize(picture, at: location, to: picture.target)
            }
            return
        }
        let text = Self.render(fresh)
        var selection = selectedRange()
        // Under the caret, a change from outside is an undo or a redo: the
        // caret goes to what came back, as in Notion.
        if window?.firstResponder === self, let end = Self.changeEnd(from: string, to: text.string) {
            selection = NSRange(location: end, length: 0)
        }
        textStorage?.setAttributedString(text)
        restyle()
        redrawPictures()
        setSelectedRange(NSRange(location: min(selection.location, text.length), length: 0))
        needsDisplay = true
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
    }

    /// Where the changed stretch of `new` ends; nil when the words are the same.
    static func changeEnd(from old: String, to new: String) -> Int? {
        let a = Array(old.utf16), b = Array(new.utf16)
        guard a != b else { return nil }
        var head = 0
        while head < min(a.count, b.count), a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < min(a.count, b.count) - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        return b.count - tail
    }

    func flush() {
        tables.values.forEach { $0.commit() }
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        save()
    }

    private func save() {
        guard let rowId, let store else { return }
        separatePictures()
        do {
            try store.dispatch([.setPageContent(id: rowId, items: items)])
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    override func didChangeText() {
        super.didChangeText()
        if !hasMarkedText() {
            ensureTail()
            formatMarker()
            formatMark()
            formLinks(all: pasting)
            renumber()
            restyle()
        }
        redrawPictures()
        needsDisplay = true
        followSlash()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private var pasting = false
    let slashMenu = SlashMenu()

    @objc private func linkArrived() {
        guard let textStorage, !hasMarkedText() else { return }
        let selection = selectedRange()
        PageLinks.refresh(textStorage, attributes: Self.textAttributes)
        setSelectedRange(selection)
        restyle()
        redrawPictures()
        needsDisplay = true
        // The pane takes its height from the text.
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
    }

    private func formLinks(all: Bool) {
        guard let textStorage, selectedRange().length == 0 else { return }
        let caret = selectedRange().location
        let length = textStorage.length
        let moved = PageLinks.form(textStorage, attributes: Self.textAttributes, caret: caret, all: all)
        guard textStorage.length != length else { return }
        setSelectedRange(NSRange(location: moved, length: 0))
        typingAttributes = Self.textAttributes
    }

    /// The pasteboard gets the selection as markdown: a box, a bullet or a
    /// chip is spelled out, not left as an unknown character.
    private func spell(_ part: NSAttributedString?) {
        guard let part, part.length > 0 else { return }
        var held = false
        part.enumerateAttribute(.attachment, in: NSRange(location: 0, length: part.length)) { value, _, _ in
            if value is HeldBlock { held = true }
        }
        let markdown = PageLists.markdown(part)
        guard !held, markdown != part.string else { return }
        Clipboard.board.clearContents()
        Clipboard.board.setString(markdown, forType: .string)
    }

    private var selectedPart: NSAttributedString? {
        textStorage?.attributedSubstring(from: selectedRange())
    }

    override func copy(_ sender: Any?) {
        let part = selectedPart
        super.copy(sender)
        spell(part)
    }

    override func cut(_ sender: Any?) {
        let part = selectedPart
        super.cut(sender)
        spell(part)
    }

    /// Pasted markdown lists and headings arrive as lists and headings.
    private func pasteMarkdown() -> Bool {
        guard let textStorage, let text = Clipboard.board.string(forType: .string),
              text.range(of: "(?m)^ *(- |[0-9]+\\. |## |---$)", options: .regularExpression) != nil
                || text.components(separatedBy: "\n").contains(where: {
                    PageMarks.shown($0, attributes: [:]).string != $0
                })
        else { return false }
        let shown = NSMutableAttributedString(
            attributedString: PageLists.shown(text, attributes: Self.textAttributes)
        )
        var range = selectedRange()
        let start = caretLine.location
        if let own = PageLists.marker(textStorage, at: start), range.location >= start + own.length,
           let first = PageLists.marker(shown, at: 0), first.sign == nil
        {
            if range.location == start + own.length {
                // The empty item (or its head) takes the pasted marker.
                range = NSRange(location: start, length: NSMaxRange(range) - start)
            } else {
                shown.deleteCharacters(in: NSRange(location: 0, length: first.length))
            }
        }
        insertText(shown, replacementRange: range)
        return true
    }

    // MARK: - Lists

    private var caretLine: NSRange {
        (string as NSString).lineRange(for: NSRange(location: selectedRange().location, length: 0))
    }

    /// Typing `- `, `[] ` or `[ ] ` at the start of a line turns it into a
    /// bullet or a checkbox.
    private func formatMarker() {
        guard let textStorage, selectedRange().length == 0 else { return }
        if changeMarker() { return }
        let line = caretLine
        var typed = (string as NSString).substring(
            with: NSRange(location: line.location, length: selectedRange().location - line.location)
        )
        let tabs = typed.prefix { $0 == "\t" }.count
        typed.removeFirst(tabs)
        let replacement: NSAttributedString
        let attributes = Self.textAttributes
        if tabs == 0, typed != "---", let sign = PageLists.Sign.allCases.first(where: { $0.prefix == typed }) {
            replacement = PageLists.signed(sign, attributes: attributes)
        } else if tabs == 0, typed == "---" {
            let divider = NSMutableAttributedString(attributedString: PageLists.signed(.divider, attributes: attributes))
            divider.append(NSAttributedString(string: "\n", attributes: attributes))
            replacement = divider
        } else if typed.range(of: "^(•  |- )?\\[[ xX]?\\] $", options: .regularExpression) != nil {
            replacement = PageLists.box(checked: typed.lowercased().contains("x"), attributes: Self.textAttributes)
        } else if typed.range(of: "^•  [0-9]+\\. $", options: .regularExpression) != nil {
            // A bullet that gets a number becomes a numbered item.
            replacement = NSAttributedString(
                string: String(typed.dropFirst(PageLists.bullet.count)), attributes: Self.textAttributes
            )
        } else if typed == "- " || typed == "* " {
            replacement = NSAttributedString(string: PageLists.bullet, attributes: Self.textAttributes)
        } else {
            return
        }
        textStorage.replaceCharacters(
            in: NSRange(location: line.location + tabs, length: typed.utf16.count), with: replacement
        )
        setSelectedRange(NSRange(location: line.location + tabs + replacement.length, length: 0))
    }

    /// Typing the closing sign of a mark dresses the words.
    private func formatMark() {
        guard typed, !pasting, let textStorage, selectedRange().length == 0 else { return }
        let line = caretLine.location
        let head = textStorage.attributedSubstring(from: NSRange(location: line, length: selectedRange().location - line))
        guard let found = PageMarks.typed(head, attributes: Self.textAttributes) else { return }
        textStorage.replaceCharacters(
            in: NSRange(location: line + found.range.location, length: found.range.length), with: found.shown
        )
        setSelectedRange(NSRange(location: line + found.range.location + found.shown.length, length: 0))
        // What comes next is plain again.
        typingAttributes = Self.textAttributes
    }

    /// A marker typed at the head of an item turns it into the other kind.
    private func changeMarker() -> Bool {
        guard let textStorage else { return false }
        let line = caretLine
        let caret = selectedRange().location
        guard let marker = PageLists.marker(textStorage, at: line.location),
              caret > line.location + marker.length
        else { return false }
        let head = line.location + marker.length
        let typed = (string as NSString).substring(with: NSRange(location: head, length: caret - head))
        let attributes = Self.textAttributes
        var indent = marker.indent
        let replacement: NSAttributedString
        if typed == "- " || typed == "* " {
            replacement = NSAttributedString(string: PageLists.bullet, attributes: attributes)
        } else if typed.range(of: "^\\[[ xX]?\\] $", options: .regularExpression) != nil {
            replacement = PageLists.box(checked: typed.lowercased().contains("x"), attributes: attributes)
        } else if typed.range(of: "^[0-9]+\\. $", options: .regularExpression) != nil {
            replacement = NSAttributedString(string: typed, attributes: attributes)
        } else if typed == PageLists.Sign.subheading.prefix {
            replacement = PageLists.signed(.subheading, attributes: attributes)
            indent = 0
        } else {
            return false
        }
        let start = line.location + (indent == 0 ? 0 : indent)
        textStorage.replaceCharacters(in: NSRange(location: start, length: caret - start), with: replacement)
        setSelectedRange(NSRange(location: start + replacement.length, length: 0))
        return true
    }

    private func renumber() {
        guard let textStorage, selectedRange().length == 0 else { return }
        let before = textStorage.string
        let caret = PageLists.renumber(textStorage, caret: selectedRange().location)
        if textStorage.string != before { setSelectedRange(NSRange(location: caret, length: 0)) }
    }

    /// The dot of each bullet: the board's 4 pt, on the axis of the icons
    /// above. The `•` it stands for is kept in the text, unpainted.
    private func drawDots() {
        guard let textStorage else { return }
        let text = textStorage.string as NSString
        var start = 0
        NSColor.secondaryLabelColor.setFill()
        while start < text.length {
            if let marker = PageLists.marker(textStorage, at: start), marker.next == PageLists.bullet,
               let line = SoftSelection.rects(self, NSRange(location: start + marker.indent, length: 1)).first
            {
                let x = textContainerOrigin.x + CGFloat(marker.indent) * textStep
                    + Layout.checkboxSize / 2
                NSBezierPath(ovalIn: NSRect(x: x - 2, y: line.midY - 3, width: 4, height: 4)).fill()
            }
            start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
        }
    }

    /// List items hang their wrapped lines under the text and sit closer
    /// together than paragraphs.
    private func restyle() {
        guard let textStorage else { return }
        let text = textStorage.string as NSString
        var start = 0
        textStorage.beginEditing()
        // A marker that is gone takes its spacing with it.
        textStorage.removeAttribute(.kern, range: NSRange(location: 0, length: textStorage.length))
        textStorage.addAttribute(
            .font, value: NSFont.systemFont(ofSize: Typography.taskSize),
            range: NSRange(location: 0, length: textStorage.length)
        )
        textStorage.addAttribute(
            .foregroundColor, value: Palette.textPrimary,
            range: NSRange(location: 0, length: textStorage.length)
        )
        while start < text.length {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            if !(textStorage.attribute(.attachment, at: start, effectiveRange: nil) is HeldBlock),
               let base = Self.textAttributes[.paragraphStyle] as? NSParagraphStyle,
               let style = base.mutableCopy() as? NSMutableParagraphStyle
            {
                var bulletAt: Int?
                if let marker = PageLists.marker(textStorage, at: start) {
                    style.headIndent = CGFloat(marker.indent) * textStep
                        + textStorage.attributedSubstring(from: NSRange(
                            location: start + marker.indent, length: marker.length - marker.indent
                        )).size().width
                    style.paragraphSpacing = 8
                    if marker.next == PageLists.bullet { bulletAt = start + marker.indent }
                }
                if let sign = PageLists.marker(textStorage, at: start)?.sign {
                    Self.dress(sign, line: line, style: style, in: textStorage)
                }
                style.tabStops = []
                style.defaultTabInterval = textStep
                // A bullet or a number stands a little in, on the icons'
                // axis, and its words start where a task's do (one step).
                var sign: (at: Int, length: Int, inset: CGFloat)?
                let font = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: Typography.taskSize)]
                if let bulletAt {
                    sign = (bulletAt, PageLists.bullet.utf16.count, PageLists.bulletInset)
                    textStorage.addAttribute(
                        .foregroundColor, value: NSColor.clear, range: NSRange(location: bulletAt, length: 1)
                    )
                } else if let marker = PageLists.marker(textStorage, at: start), marker.checked != nil {
                    sign = (start + marker.indent, marker.length - marker.indent, 0)
                } else if let marker = PageLists.marker(textStorage, at: start),
                          let next = marker.next, next != PageLists.bullet
                {
                    let range = NSRange(location: start + marker.indent, length: marker.length - marker.indent)
                    let digits = (text.substring(with: range).trimmingCharacters(in: .whitespaces) as NSString)
                        .size(withAttributes: font).width
                    sign = (range.location, range.length, max(0, Layout.checkboxSize / 2 - digits / 2))
                    textStorage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
                }
                if let sign {
                    let indent = CGFloat(sign.at - start) * textStep
                    // A box and its space are a step wide by themselves.
                    (textStorage.attribute(.attachment, at: sign.at, effectiveRange: nil)
                        as? PageLists.CheckAttachment)?.fit(textStep)
                    let isBox = textStorage.attribute(.attachment, at: sign.at, effectiveRange: nil) != nil
                    let width = isBox
                        ? textStep
                        : (text.substring(with: NSRange(location: sign.at, length: sign.length)) as NSString)
                            .size(withAttributes: font).width
                    style.firstLineHeadIndent = sign.inset
                    style.tabStops = (1...8).map {
                        NSTextTab(textAlignment: .left, location: CGFloat($0) * textStep + sign.inset)
                    }
                    let room = textStep - sign.inset - width
                    style.headIndent = indent + max(textStep, sign.inset + width + min(0, room))
                    if room != 0 {
                        textStorage.addAttribute(
                            // Not on the last space: a caret leaves that kern out.
                            .kern, value: room, range: NSRange(location: sign.at + max(0, sign.length - 2), length: 1)
                        )
                    }
                }
                textStorage.addAttribute(.paragraphStyle, value: style, range: line)
            }
            start = NSMaxRange(line)
        }
        PageMarks.dress(textStorage)
        textStorage.endEditing()
    }

    private static func dress(
        _ sign: PageLists.Sign, line: NSRange, style: NSMutableParagraphStyle, in text: NSTextStorage
    ) {
        // The sign's own indent is not a list's.
        style.headIndent = 0
        style.paragraphSpacing = 8
        if sign == .subheading {
            // The note's one heading: the text's size, heavier, with air above.
            style.paragraphSpacingBefore = 8
            text.addAttribute(
                .font, value: NSFont.systemFont(ofSize: Typography.taskSize, weight: .semibold), range: line
            )
        }
    }

    /// The line of a divider.
    private func drawSigns() {
        guard let textStorage else { return }
        let text = textStorage.string as NSString
        var start = 0
        while start < text.length {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            if PageLists.marker(textStorage, at: start)?.sign == .divider,
               let area = SoftSelection.rects(self, line).first
            {
                NSColor.separatorColor.setFill()
                NSRect(
                    x: textContainerOrigin.x, y: area.midY.rounded(),
                    width: bounds.width - textContainerOrigin.x * 2, height: 1
                ).fill()
            }
            start = NSMaxRange(line)
        }
    }

    // MARK: - «/»

    /// Where the «/» that opened the menu stands.
    private var slash: Int?

    /// A single letter is being typed, not deleted or put in by the app.
    private var typed = false

    override func insertText(_ string: Any, replacementRange: NSRange) {
        typed = (string as? String)?.count == 1
        defer { typed = false }
        openLineBesidePicture(string, replacementRange: replacementRange)
        super.insertText(string, replacementRange: replacementRange)
        guard string as? String == "/", !hasMarkedText(), let window else { return }
        let at = selectedRange().location - 1
        let text = self.string as NSString
        let before = at > 0 ? text.character(at: at - 1) : 10
        guard at >= 0, [10, 32, 9, 0xFFFC].contains(Int(before)) else { return }
        slash = at
        slashMenu.onPick = { [weak self] in self?.apply($0) }
        slashMenu.onClose = { [weak self] in self?.slash = nil }
        slashMenu.open(
            at: firstRect(forCharacterRange: NSRange(location: at, length: 1), actualRange: nil), in: window
        )
    }

    /// A cursor left beside a picture (there was no line to step to) writes
    /// on a line of its own, never into the picture's.
    private func openLineBesidePicture(_ string: Any, replacementRange: NSRange) {
        let caret = selectedRange()
        guard byUser, string is String,
              replacementRange.location == NSNotFound || replacementRange == caret, caret.length == 0, !hasMarkedText(),
              (string as? String)?.isEmpty == false, (string as? String)?.hasPrefix("\n") == false,
              let textStorage
        else { return }
        let breaks = NSAttributedString(string: "\n", attributes: Self.textAttributes)
        if isPicture(at: caret.location - 1) {
            guard shouldChangeText(in: caret, replacementString: "\n") else { return }
            textStorage.insert(breaks, at: caret.location)
            didChangeText()
            super.setSelectedRanges(
                [NSValue(range: NSRange(location: caret.location + 1, length: 0))],
                affinity: .downstream, stillSelecting: false
            )
        } else if isPicture(at: caret.location) {
            guard shouldChangeText(in: caret, replacementString: "\n") else { return }
            textStorage.insert(breaks, at: caret.location)
            didChangeText()
            super.setSelectedRanges(
                [NSValue(range: caret)], affinity: .downstream, stillSelecting: false
            )
        }
        typingAttributes = Self.textAttributes
    }

    /// The menu follows what is typed after the «/», and goes with it.
    private func followSlash() {
        guard let slash else { return }
        let text = string as NSString
        let caret = selectedRange()
        guard caret.length == 0, slash < text.length, caret.location > slash,
              text.character(at: slash) == 47
        else { return slashMenu.close() }
        let query = text.substring(with: NSRange(location: slash + 1, length: caret.location - slash - 1))
        let found = SlashBlock.matching(query)
        if query.contains("\n") || query.hasPrefix(" ") || found.isEmpty { return slashMenu.close() }
        slashMenu.show(found)
    }

    override func doCommand(by selector: Selector) {
        if slash != nil {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return slashMenu.move(-1)
            case #selector(NSResponder.moveDown(_:)): return slashMenu.move(1)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                return slashMenu.pick()
            case #selector(NSResponder.cancelOperation(_:)): return slashMenu.close()
            default: break
            }
        }
        super.doCommand(by: selector)
    }

    /// Takes «/query» out and turns the line into the picked block.
    func apply(_ block: SlashBlock) {
        guard let slash, let textStorage else { return }
        let typed = NSRange(location: slash, length: max(0, selectedRange().location - slash))
        self.slash = nil
        slashMenu.close()
        insertText("", replacementRange: typed)
        if block == .table {
            insertTable(TableMarkdown.empty)
            return
        }
        let attributes = Self.textAttributes
        var line = caretLine
        var caret = selectedRange().location
        if block == .divider {
            var content = (string as NSString).substring(with: line)
            if content.hasSuffix("\n") { content.removeLast() }
            let rule = NSMutableAttributedString()
            if !content.isEmpty { rule.append(NSAttributedString(string: "\n", attributes: attributes)) }
            rule.append(PageLists.signed(.divider, attributes: attributes))
            rule.append(NSAttributedString(string: "\n", attributes: attributes))
            insertText(rule, replacementRange: NSRange(location: line.location + content.utf16.count, length: 0))
            return
        }
        let marker = PageLists.marker(textStorage, at: line.location)
        let indent = marker?.indent ?? 0
        line = NSRange(location: line.location + indent, length: max(0, (marker?.length ?? 0) - indent))
        let head: NSAttributedString = switch block {
        case .subheading: PageLists.signed(.subheading, attributes: attributes)
        case .bullet: NSAttributedString(string: PageLists.bullet, attributes: attributes)
        case .number: NSAttributedString(string: "1. ", attributes: attributes)
        case .todo: PageLists.box(checked: false, attributes: attributes)
        case .text, .divider, .table: NSAttributedString()
        }
        caret = max(line.location, caret - line.length) + head.length
        insertText(head, replacementRange: line)
        setSelectedRange(NSRange(location: caret, length: 0))
        didChangeText()
    }

    func nextLine() {
        let line = caretLine
        var end = NSMaxRange(line)
        if (string as NSString).substring(with: line).hasSuffix("\n") { end -= 1 }
        setSelectedRange(NSRange(location: end, length: 0))
        insertNewline(nil)
    }

    /// ⇧↩: a plain new line, without the list carrying on.
    override func keyDown(with event: NSEvent) {
        let was = byUser
        byUser = true
        defer { byUser = was }
        if event.keyCode == 36, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
           !hasMarkedText()
        {
            insertText("\n", replacementRange: selectedRange())
            typingAttributes = Self.textAttributes
            return
        }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if tableFromLine() { return }
        guard let textStorage, selectedRange().length == 0,
              let marker = PageLists.marker(textStorage, at: caretLine.location)
        else {
            super.insertNewline(sender)
            return
        }
        let line = caretLine
        let content = (string as NSString).substring(with: line).trimmingCharacters(in: .newlines)
        // A subheading is one line.
        if marker.sign != nil {
            insertText("\n", replacementRange: selectedRange())
            return
        }
        // Return on an empty item goes a level up, then ends the list.
        if content.utf16.count <= marker.length {
            if marker.indent > 0 {
                changeIndent(by: -1)
                return
            }
            insertText("", replacementRange: NSRange(location: line.location, length: content.utf16.count))
            return
        }
        let next = NSMutableAttributedString(string: "\n", attributes: Self.textAttributes)
        next.append(NSAttributedString(
            string: String(repeating: "\t", count: marker.indent), attributes: Self.textAttributes
        ))
        next.append(marker.next.map { NSAttributedString(string: $0, attributes: Self.textAttributes) }
            ?? PageLists.box(checked: false, attributes: Self.textAttributes))
        insertText(next, replacementRange: selectedRange())
    }

    /// ⌫ right after a marker removes the whole marker.
    override func deleteBackward(_ sender: Any?) {
        if deleteAtEdge() { return }
        let caret = selectedRange()
        // ⌫ at the start of the line under a picture picks the picture (an
        // empty line goes with it) instead of pulling the words into it.
        if caret.length == 0, isPicture(at: caret.location - 2) {
            let text = self.string as NSString
            if caret.location == text.length || text.character(at: caret.location) == 10 {
                insertText("", replacementRange: NSRange(location: caret.location - 1, length: 1))
            }
            setSelectedRange(NSRange(location: caret.location - 2, length: 1))
            return
        }
        let start = caretLine.location
        if caret.length == 0, let textStorage, let marker = PageLists.marker(textStorage, at: start),
           caret.location == start + marker.length
        {
            if marker.indent > 0 {
                changeIndent(by: -1)
                return
            }
            insertText("", replacementRange: NSRange(location: start, length: marker.length))
            return
        }
        super.deleteBackward(sender)
    }

    override func insertTab(_ sender: Any?) {
        if !changeIndent(by: 1) { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        changeIndent(by: -1)
    }

    /// Tab and ⇧Tab move the list item under the caret a level in or out; an
    /// item goes at most one level under the one above. `false` off a list.
    @discardableResult
    private func changeIndent(by step: Int) -> Bool {
        let selection = selectedRange()
        let text = string as NSString
        let lines = text.lineRange(for: selection)
        let firstEnd = NSMaxRange(text.lineRange(for: NSRange(location: selection.location, length: 0)))
        guard selection.length > 0, NSMaxRange(selection) > firstEnd else { return changeLineIndent(by: step) }
        var start = lines.location
        var end = NSMaxRange(lines)
        var listed = false
        while start < end {
            setSelectedRange(NSRange(location: start, length: 0))
            let length = (string as NSString).length
            listed = changeLineIndent(by: step) || listed
            end += (string as NSString).length - length
            start = NSMaxRange((string as NSString).lineRange(for: NSRange(location: start, length: 0)))
        }
        // The lines stay selected, for the next Tab.
        let kept = listed ? NSRange(location: lines.location, length: end - lines.location) : selection
        setSelectedRange(kept)
        return listed
    }

    private func changeLineIndent(by step: Int) -> Bool {
        guard let textStorage else { return false }
        let start = caretLine.location
        guard let marker = PageLists.marker(textStorage, at: start), marker.sign == nil else { return false }
        var limit = 0
        if start > 0 {
            let above = (string as NSString).lineRange(for: NSRange(location: start - 1, length: 0))
            if let parent = PageLists.marker(textStorage, at: above.location) { limit = parent.indent + 1 }
        }
        let level = max(0, min(marker.indent + step, step > 0 ? limit : marker.indent))
        guard level != marker.indent else { return true }
        let caret = selectedRange()
        let tabs = NSAttributedString(string: String(repeating: "\t", count: level), attributes: Self.textAttributes)
        insertText(tabs, replacementRange: NSRange(location: start, length: marker.indent))
        setSelectedRange(NSRange(
            location: max(start + level, caret.location + level - marker.indent), length: caret.length
        ))
        return true
    }

    /// A click on a checkbox ticks it.
    private func boxHit(at point: NSPoint) -> (location: Int, box: PageLists.CheckAttachment)? {
        guard let textStorage, textStorage.length > 0 else { return nil }
        let index = characterIndexForInsertion(at: point)
        let line = (string as NSString).lineRange(for: NSRange(location: min(index, textStorage.length), length: 0))
        guard line.location < textStorage.length,
              let marker = PageLists.marker(textStorage, at: line.location), marker.checked != nil,
              index - line.location <= marker.indent + 1,
              let box = textStorage.attribute(.attachment, at: line.location + marker.indent, effectiveRange: nil)
                as? PageLists.CheckAttachment,
              let window
        else { return nil }
        let rect = window.convertFromScreen(firstRect(
            forCharacterRange: NSRange(location: line.location + marker.indent, length: 1), actualRange: nil
        ))
        guard convert(rect, from: nil).insetBy(dx: -7, dy: -7).contains(point) else { return nil }
        return (line.location + marker.indent, box)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hoveredLink = link(at: convert(event.locationInWindow, from: nil))?.range
        overlay.hovered = media(under: convert(event.locationInWindow, from: nil))?.picture.blockId
        pointAtBox(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredLink = nil
        overlay.hovered = nil
    }

    private var hoveredLink: NSRange? {
        didSet { if hoveredLink != oldValue { needsDisplay = true } }
    }

    private func link(at point: NSPoint) -> (range: NSRange, url: URL)? {
        textStorage.map(PageLinks.chips)?.first { link in
            PageLinks.plates(self, link.range).contains { $0.contains(point) }
        }
    }

    /// A click without a pull opens the link; a pull selects text as usual.
    private func openLink(with event: NSEvent) -> Bool {
        guard event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.shift, .option, .control]),
              let link = link(at: convert(event.locationInWindow, from: nil)), let window
        else { return false }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                NSWorkspace.shared.open(link.url)
                return true
            }
            if hypot(next.locationInWindow.x - event.locationInWindow.x,
                     next.locationInWindow.y - event.locationInWindow.y) > 3 { return false }
        }
        return false
    }

    // Not to AppKit: it answers ⌥ with the crosshair.
    override func flagsChanged(with event: NSEvent) { nextResponder?.flagsChanged(with: event) }

    override func cursorUpdate(with event: NSEvent) {
        super.cursorUpdate(with: event)
        pointAtBox(event)
    }

    private func pointAtBox(_ event: NSEvent) {
        if let cursor = pointer(at: event.locationInWindow, flags: event.modifierFlags) {
            cursor.set()
        } else if event.modifierFlags.contains(.option) {
            NSCursor.iBeam.set()
        }
    }

    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? {
        let here = convert(point, from: nil)
        for table in tables.values where table.frame.contains(here) {
            if let cursor = table.cursor(at: table.convert(here, from: self)) { return cursor }
        }
        if handleHit(at: here) != nil { return .resizeLeftRight }
        if media(under: here)?.picture.isVideo == true { return .pointingHand }
        return boxHit(at: here) != nil || link(at: here) != nil ? .pointingHand : nil
    }

    private func toggleBox(at point: NSPoint) -> Bool {
        guard let textStorage, let (location, box) = boxHit(at: point) else { return false }
        let ticked = NSMutableAttributedString(attachment: PageLists.CheckAttachment(checked: !box.checked))
        ticked.addAttributes(Self.textAttributes, range: NSRange(location: 0, length: 1))
        textStorage.replaceCharacters(in: NSRange(location: location, length: 1), with: ticked)
        didChangeText()
        flush()
        return true
    }

    override func resignFirstResponder() -> Bool {
        if timer != nil, !hasMarkedText() {
            formLinks(all: true)
            restyle()
        }
        slashMenu.close()
        flush()
        let done = super.resignFirstResponder()
        // One selection in the app: it goes where the keys go.
        if done, selectedRange().length > 0 {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        }
        needsDisplay = true
        DispatchQueue.main.async { [weak self] in self?.redrawPictures() }
        return done
    }

    // MARK: - Selection, keys

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawDots()
        drawSigns()
        PageLinks.drawPlates(in: self, hovered: hoveredLink)
        SoftSelection.fill(SoftSelection.rects(self, selectedRange()), SoftSelection.ink(in: window))
        if let find {
            for (index, hit) in NoteFind.hits(in: string, query: find.query).enumerated() {
                let rects = SoftSelection.rects(self, hit)
                SoftSelection.fill(rects, SoftSelection.found)
                // The place the capsule stands on: twice as strong.
                if index == find.at { SoftSelection.fill(rects, SoftSelection.found) }
            }
        }
        if let query = store?.filterText?.trimmingCharacters(in: .whitespaces), !query.isEmpty {
            for hit in SoftSelection.matches(self, query) {
                SoftSelection.fill(SoftSelection.rects(self, hit), SoftSelection.found)
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let query = store?.filterText?.trimmingCharacters(in: .whitespaces) ?? ""
            let key = query.isEmpty ? "" : query + "\u{1}" + string
            guard key != lit else { return }
            lit = key
            SoftSelection.light(self, query)
        }
    }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) {
        var ranges = ranges
        if ranges.count == 1, let range = ranges.first?.rangeValue, range.length == 0, let textStorage,
           range.location < textStorage.length,
           textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) is PageLists.SignAttachment
        {
            // ← from the head of the words goes on to the line above.
            let back = selectedRange() == NSRange(location: range.location + 1, length: 0) && range.location > 0
            ranges = [NSValue(range: NSRange(location: range.location + (back ? -1 : 1), length: 0))]
        }
        if byUser, ranges.count == 1, let range = ranges.first?.rangeValue, range.length == 0 {
            ranges = [NSValue(range: NSRange(location: steppedOver(range.location), length: 0))]
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        SoftSelection.hush(self)
        needsDisplay = true
        overlay.needsDisplay = true
        updateInsertionPointStateAndRestartTimer(true)
        typingAttributes = Self.textAttributes
        if let textStorage, selectedRange().length == 0 {
            let spans = PageMarks.typing(textStorage, at: selectedRange().location)
            if !spans.isEmpty { typingAttributes[PageMarks.key] = spans }
        }
        redrawPictures()
        if slash != nil, !stillSelecting { DispatchQueue.main.async { [weak self] in self?.followSlash() } }
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    private func isPicture(at location: Int) -> Bool {
        guard let textStorage, location >= 0, location < textStorage.length else { return false }
        return textStorage.attribute(.attachment, at: location, effectiveRange: nil) is PictureAttachment
    }

    /// True while the person's own click or key is being handled. Only then
    /// does the cursor step over a picture: inserts, undo, paste and writes
    /// from outside (MCP) place it where they mean to.
    private var byUser = false

    func asUser(_ action: () -> Void) {
        let was = byUser
        byUser = true
        defer { byUser = was }
        action()
    }

    /// No cursor stands beside a picture or a video in its line (owner
    /// 2026-12-23): a click or an arrow that lands there goes on to the line
    /// below or back to the line above, whichever way it was going. Where
    /// there is no line that way it stays, unseen, and typing there opens a
    /// line of its own (`insertText`).
    private func steppedOver(_ location: Int) -> Int {
        let was = selectedRange()
        var at = location
        for _ in 0..<(textStorage?.length ?? 0) {
            let picture: Int
            if isPicture(at: at) { picture = at } else if isPicture(at: at - 1) { picture = at - 1 } else { break }
            let forward: Bool
            if was.length > 0, was.location == picture {
                forward = at != picture
            } else if was.location == location {
                forward = at != picture
            } else {
                forward = was.location < picture
            }
            let next = forward ? picture + 2 : picture - 1
            guard next >= 0, next <= (textStorage?.length ?? 0) else { break }
            at = next
        }
        return at
    }

    override func deleteForward(_ sender: Any?) {
        let caret = selectedRange()
        // Delete at the end of the line above picks the block, not its break.
        if caret.length == 0, isPicture(at: caret.location + 1),
           (string as NSString).character(at: caret.location) == 10 {
            setSelectedRange(NSRange(location: caret.location + 1, length: 1))
            return
        }
        super.deleteForward(sender)
    }

    override func moveDown(_ sender: Any?) {
        let x = caretWindowX
        if caretOnLine(last: true), onMoveDownPastEnd?(x) == true { return }
        super.moveDown(sender)
        enterTable(last: false, x: x)
    }

    override func moveLeft(_ sender: Any?) {
        super.moveLeft(sender)
        enterTable(last: true, x: .greatestFiniteMagnitude)
    }

    override func moveRight(_ sender: Any?) {
        super.moveRight(sender)
        enterTable(last: false, x: 0)
    }

    override func moveUp(_ sender: Any?) {
        if caretOnLine(last: false) {
            onMoveUpPastStart?(caretWindowX)
            return
        }
        let x = caretWindowX
        super.moveUp(sender)
        enterTable(last: true, x: x)
    }

    // MARK: - Pictures: click, drag, paste

    private func picture(at point: NSPoint) -> (location: Int, picture: PictureAttachment)? {
        pictureFrames().first { $0.2.contains(point) }.map { ($0.0, $0.1) }
    }

    // MARK: - Size and video

    private func media(under point: NSPoint) -> (location: Int, picture: PictureAttachment, rect: NSRect)? {
        pictureFrames().first { $0.2.insetBy(dx: -4, dy: 0).contains(point) }.map { ($0.0, $0.1, $0.2) }
    }

    private func handleHit(at point: NSPoint) -> (location: Int, picture: PictureAttachment, rect: NSRect)? {
        guard let hit = media(under: point), ResizeHandle.zone(hit.rect).contains(point) else { return nil }
        return hit
    }

    /// The right edge follows the pointer; the picture stays at the left and
    /// keeps its proportions. A double click gives it back its own size.
    private func pull(
        _ hit: (location: Int, picture: PictureAttachment, rect: NSRect), with event: NSEvent
    ) {
        guard let window else { return }
        // Text still waiting to be saved goes first.
        flush()
        let before = hit.picture.target
        overlay.pulling = hit.picture.blockId
        defer { overlay.pulling = nil }
        if event.clickCount == 2 {
            settle(hit.picture, on: 0, animated: false)
            store(width: hit.picture)
            return
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            NSCursor.resizeLeftRight.set()
            let moved = next.locationInWindow.x - event.locationInWindow.x
            let step = ResizeHandle.snap(
                hit.rect.width + moved,
                minimum: hit.picture.isVideo ? Layout.videoMinPull : Layout.imageMinPull,
                limit: bounds.width, full: Layout.mediaFullWidth
            )
            if step != hit.picture.target { settle(hit.picture, on: step, animated: true) }
            autoscroll(with: next)
        }
        if hit.picture.target != before { store(width: hit.picture) }
    }

    /// Takes the picture to a width, gliding from the one it is drawn at.
    private func settle(_ picture: PictureAttachment, on width: CGFloat, animated: Bool) {
        picture.target = width
        let apply = { [weak self] (value: CGFloat) in
            guard let self, let location = pictures.first(where: { $0.picture === picture })?.location
            else { return }
            resize(picture, at: location, to: value)
        }
        guard animated, width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            apply(width)
            return
        }
        let drawn = picture.size(forWidth: bounds.width).width
        Glide.value(
            picture, "width", from: drawn, to: min(width, bounds.width), law: Motion.fast.eased,
            apply: apply, done: { apply(picture.target) }
        )
    }

    private func resize(_ picture: PictureAttachment, at location: Int, to width: CGFloat) {
        guard let textStorage, location < textStorage.length else { return }
        picture.width = width
        textStorage.edited(.editedAttributes, range: NSRange(location: location, length: 1), changeInLength: 0)
        redrawPictures()
        needsDisplay = true
        // The pane takes its height from the text.
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
    }

    private func store(width picture: PictureAttachment) {
        guard let rowId, let store else { return }
        do {
            try store.dispatch([.setMediaWidth(id: rowId, block: picture.blockId, width: UInt32(picture.target))])
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    fileprivate func play(_ picture: PictureAttachment, from control: GlassButton? = nil) {
        guard players[picture.blockId] == nil else { return }
        let view = NotePlayer(url: URL(fileURLWithPath: picture.path), control: control)
        players[picture.blockId] = view
        view.onReturn = { [weak self] in self?.redrawPictures() }
        // The text view hears no pointer over the player: the player says it.
        view.onHover = { [weak self] inside in
            guard let self, let window = self.window else { return }
            if inside {
                self.overlay.hovered = picture.blockId
            } else if self.media(under: self.convert(window.mouseLocationOutsideOfEventStream, from: nil))?.picture.blockId
                != picture.blockId {
                self.overlay.hovered = nil
            }
        }
        addSubview(view)
        redrawPictures()
        view.take(control)
        view.go()
    }

    private func placePlayers() {
        overlay.playing = Set(players.keys)
        guard !players.isEmpty else { return }
        let frames = pictureFrames()
        for (block, view) in players {
            if let found = frames.first(where: { $0.1.blockId == block }) {
                if !view.inScreenWindow { view.frame = found.2 }
            } else {
                view.shut()
                view.removeFromSuperview()
                players[block] = nil
                overlay.playing.remove(block)
            }
        }
    }

    /// Closes every playing video, back to its still: the note is shut
    /// (owner 2026-12-21, at once).
    func closeVideos() {
        guard !players.isEmpty else { return }
        for view in players.values {
            view.shut()
            view.removeFromSuperview()
        }
        players.removeAll()
        redrawPictures()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window
            )
        } else {
            closeVideos()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        closeVideos()
    }

    @objc private func windowClosing() { closeVideos() }

    // MARK: - Quick Look

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.attach(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.detach(panel)
    }

    override func mouseDown(with event: NSEvent) {
        let was = byUser
        byUser = true
        defer { byUser = was }
        if toggleBox(at: convert(event.locationInWindow, from: nil)) || openLink(with: event) { return }
        if let handle = handleHit(at: convert(event.locationInWindow, from: nil)) {
            pull(handle, with: event)
            return
        }
        guard let window, let hit = picture(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        window.makeFirstResponder(self)
        setSelectedRange(NSRange(location: hit.location, length: 1))
        var dragged = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                overlay.dropY = nil
                if dragged {
                    movePicture(at: hit.location, to: dropIndex(at: convert(next.locationInWindow, from: nil)))
                } else if hit.picture.isVideo {
                    play(hit.picture)
                } else if event.clickCount == 2 {
                    let paths = pictureFrames().map(\.1.path)
                    PicturePreview.shared.show(
                        paths: paths, at: paths.firstIndex(of: hit.picture.path) ?? 0, from: self
                    )
                }
                break
            }
            if !dragged, abs(next.locationInWindow.y - event.locationInWindow.y) < 4 { continue }
            dragged = true
            NSCursor.closedHand.set()
            autoscroll(with: next)
            overlay.dropY = lineY(at: dropIndex(at: convert(next.locationInWindow, from: nil)))
        }
    }

    /// The line boundary a drop at `point` means: the upper half of a line or
    /// picture drops before it, the lower half after it. Only the height
    /// counts, not where along the line the pointer is.
    func dropIndex(at point: NSPoint) -> Int {
        let end = (string as NSString).length
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return end }
        let local = CGPoint(x: 1, y: point.y - textContainerOrigin.y)
        if local.y <= 0 { return 0 }
        guard let fragment = manager.textLayoutFragment(for: local),
              let range = fragment.textElement?.elementRange
        else { return end }
        let edge = local.y > fragment.layoutFragmentFrame.midY ? range.endLocation : range.location
        return content.offset(from: content.documentRange.location, to: edge)
    }

    /// Height of the boundary in front of the line at `index`.
    private func lineY(at index: Int) -> CGFloat? {
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return nil }
        let end = (string as NSString).length
        guard let location = content.location(content.documentRange.location, offsetBy: min(index, max(0, end - 1))),
              let fragment = manager.textLayoutFragment(for: location)
        else { return nil }
        let frame = fragment.layoutFragmentFrame
        return textContainerOrigin.y + (index >= end ? frame.maxY : frame.minY)
    }

    /// Moves the picture at `location` to the line boundary `target`.
    func movePicture(at location: Int, to target: Int) {
        guard let textStorage, location < textStorage.length else { return }
        let text = textStorage.string as NSString
        var destination = min(max(target, 0), text.length)
        // The picture leaves with one of its separators.
        var source = NSRange(location: location, length: 1)
        if NSMaxRange(source) < text.length, text.character(at: NSMaxRange(source)) == 10 {
            source.length += 1
        } else if source.location > 0, text.character(at: source.location - 1) == 10 {
            source = NSRange(location: source.location - 1, length: 2)
        }
        if destination >= source.location, destination <= NSMaxRange(source) { return }
        let moved = NSMutableAttributedString(
            attributedString: textStorage.attributedSubstring(from: NSRange(location: location, length: 1))
        )
        if destination > source.location { destination -= source.length }
        textStorage.beginEditing()
        textStorage.deleteCharacters(in: source)
        let newline = NSAttributedString(string: "\n", attributes: Self.textAttributes)
        let rest = textStorage.string as NSString
        if destination == rest.length, rest.length > 0, rest.character(at: rest.length - 1) != 10 {
            moved.insert(newline, at: 0)
        } else if destination < rest.length {
            moved.append(newline)
        }
        textStorage.insert(moved, at: destination)
        textStorage.endEditing()
        didChangeText()
        flush()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)),
           Clipboard.board.availableType(from: [.png, .tiff, .fileURL]) != nil
        {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    /// ⌘V with a picture puts it at the caret; text pastes as text.
    override func paste(_ sender: Any?) {
        guard !hasMarkedText(), let files = TaskImages.pasteboardImageFiles(.general) else {
            pasting = true
            defer { pasting = false }
            if hasMarkedText() || !pasteMarkdown() { super.paste(sender) }
            return
        }
        insertPictures(paths: files.paths)
        files.cleanup()
    }

    /// Files dragged from the Finder: pictures and videos land where they
    /// were dropped.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        TaskImages.fileImagePaths(sender.draggingPasteboard) != nil
            ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        TaskImages.fileImagePaths(sender.draggingPasteboard) != nil
            ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        TaskImages.fileImagePaths(sender.draggingPasteboard) != nil
            || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let paths = TaskImages.fileImagePaths(sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        window?.makeFirstResponder(self)
        let point = convert(sender.draggingLocation, from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        insertPictures(paths: paths)
        return true
    }

    func insertPictures(paths: [String]) {
        guard let store else { return }
        for path in paths {
            flush()
            let caret = selectedRange()
            let known = Set(blocks.map(\.id))
            guard let rowId else { return }
            do {
                try store.dispatch([.addImage(id: rowId, path: path)])
            } catch {
                NSSound.beep()
                continue
            }
            // The core appends it; move it to the caret.
            guard let added = blocks.first(where: { !known.contains($0.id) }) else { continue }
            let end = pictures.first { $0.picture.blockId == added.id }?.location
            setSelectedRange(caret)
            if let end {
                // Already shown at the end by the refresh: take it from there.
                movePicture(at: end, to: caret.location)
            } else {
                insertText(Self.pictureText(PictureAttachment(block: added)), replacementRange: caret)
                let after = selectedRange().location
                let text = string as NSString
                if after == text.length || text.character(at: after) != 10 {
                    insertText(
                        NSAttributedString(string: "\n", attributes: Self.textAttributes),
                        replacementRange: NSRange(location: after, length: 0)
                    )
                } else {
                    setSelectedRange(NSRange(location: after + 1, length: 0))
                }
                flush()
            }
        }
    }

    /// One placeholder, as in Notion: an empty note asks for a description,
    /// an empty line under the caret tells about «/».
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let font = NSFont.systemFont(ofSize: Typography.taskSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.textPlaceholder]
        // On the baseline where `CenteredTextLayoutFragment` puts the text,
        // so typing replaces the placeholder in place.
        func place(_ words: String, x: CGFloat, lineTop: CGFloat) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.setShouldSmoothFonts(false)
            let baseline = lineTop + Typography.taskLineHeight / 2 + font.capHeight / 2 - 1
            NSAttributedString(string: words, attributes: attributes)
                .draw(with: NSRect(x: x, y: baseline, width: 0, height: 0), options: [])
            context.restoreGState()
        }
        guard window?.firstResponder === self else {
            if string.isEmpty { place(L10n.Detail.descriptionPlaceholder, x: textContainerOrigin.x, lineTop: textContainerOrigin.y) }
            return
        }
        guard !hasMarkedText(), selectedRange().length == 0,
              (string as NSString).substring(with: caretLine).trimmingCharacters(in: .newlines).isEmpty,
              let window
        else { return }
        let caret = convert(window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil)), from: nil)
        // Plain text, no key drawn in it (owner 2026-12-19).
        place(L10n.Detail.slashHint, x: caret.minX, lineTop: caret.minY)
    }
}

extension PageBodyTextView {
    fileprivate static func tableText(_ block: PageBlock) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 6
        paragraph.paragraphSpacingBefore = 6
        let text = NSMutableAttributedString(
            attachment: TableAttachment(blockId: block.id, markdown: block.text)
        )
        text.addAttributes(
            [.font: NSFont.systemFont(ofSize: Typography.taskSize), .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: text.length)
        )
        return text
    }

    /// ↩ on a line written `|a|b|` makes it the header of a table.
    fileprivate func tableFromLine() -> Bool {
        var line = caretLine
        var typed = (string as NSString).substring(with: line)
        if typed.hasSuffix("\n") {
            typed.removeLast()
            line.length -= 1
        }
        guard selectedRange() == NSRange(location: NSMaxRange(line), length: 0),
              typed.hasPrefix("|"), typed.hasSuffix("|"), typed.count > 2
        else { return false }
        let header = TableMarkdown.cells(typed)[0]
        let markdown = TableMarkdown.text([header, header.map { _ in "" }])
        insertText("", replacementRange: line)
        insertTable(markdown)
        return true
    }

    @objc fileprivate func menuAddTable(_ sender: Any?) {
        insertTable(TableMarkdown.empty)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let item = NSMenuItem(title: L10n.Table.add, action: #selector(menuAddTable(_:)), keyEquivalent: "")
        item.target = self
        menu?.insertItem(item, at: 0)
        menu?.insertItem(.separator(), at: 1)
        return menu
    }

    /// The core appends the block; it is then moved to the caret.
    func insertTable(_ markdown: String) {
        guard let store, !hasMarkedText() else { return }
        flush()
        let caret = selectedRange()
        let known = Set(blocks.map(\.id))
        guard let rowId else { return }
        do {
            try store.dispatch([.addTable(id: rowId, markdown: markdown)])
        } catch {
            NSSound.beep()
            return
        }
        guard let added = blocks.first(where: { !known.contains($0.id) }) else { return }
        if let end = held.first(where: { $0.block.blockId == added.id })?.location {
            setSelectedRange(caret)
            movePicture(at: end, to: caret.location)
        } else {
            insertText(Self.tableText(added), replacementRange: caret)
            separatePictures()
            didChangeText()
            flush()
        }
        redrawPictures()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            redrawPictures()
            if let table = tables[added.id] {
                table.focus(row: 0, column: 0)
            }
        }
    }

    private func resize(_ table: TableAttachment, to cells: [[String]], force: Bool = false) {
        let width = bounds.width
        let before = table.size(forWidth: width)
        table.cells = cells
        guard let textStorage, force || table.size(forWidth: width) != before,
              let location = held.first(where: { $0.block === table })?.location
        else { return }
        textStorage.edited(.editedAttributes, range: NSRange(location: location, length: 1), changeInLength: 0)
        redrawPictures()
        needsDisplay = true
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
    }

    /// The caret comes out of a table to the line above or below it.
    private func leave(_ table: TableAttachment, down: Bool, x: CGFloat) {
        guard let location = held.first(where: { $0.block === table })?.location else { return }
        window?.makeFirstResponder(self)
        let length = (string as NSString).length
        // The line under or over the table; past the head, the title.
        if !down, location == 0 {
            setSelectedRange(NSRange(location: 0, length: 0))
            onMoveUpPastStart?(x)
            return
        }
        setSelectedRange(NSRange(location: down ? min(length, location + 2) : location - 1, length: 0))
        guard let window else { return }
        let line = window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil))
        let point = convert(NSPoint(x: x, y: line.midY), from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
    }

    /// A pull that started in a cell and left the table selects in the note,
    /// with the table taken whole.
    private func spill(_ table: TableAttachment, down: Bool, to point: NSPoint) {
        guard let window, let location = held.first(where: { $0.block === table })?.location else { return }
        window.makeFirstResponder(self)
        let anchor = down ? location : min((string as NSString).length, location + 1)
        func pull(to point: NSPoint) {
            let at = characterIndexForInsertion(at: convert(point, from: nil))
            let other = down ? max(at, location + 1) : min(at, location)
            setSelectedRange(NSRange(location: min(anchor, other), length: abs(anchor - other)))
        }
        pull(to: point)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            autoscroll(with: next)
            pull(to: next.locationInWindow)
        }
    }

    /// ⌫ at the start of a line next to a block, or at the very head.
    private func deleteAtEdge() -> Bool {
        let caret = selectedRange()
        let line = caretLine
        guard caret.length == 0, caret.location == line.location, let textStorage else { return false }
        let content = (string as NSString).substring(with: line).trimmingCharacters(in: .newlines)
        if line.location == 0 {
            if textStorage.length > 0, textStorage.attribute(.attachment, at: 0, effectiveRange: nil) is HeldBlock {
                return true
            }
            guard PageLists.marker(textStorage, at: 0) == nil, let onMergeUp else { return false }
            let first = NSRange(location: 0, length: (content as NSString).length)
            let words = PageLists.markdown(textStorage.attributedSubstring(from: first))
            // What was typed is its own step; the join is one more.
            flush()
            insertText("", replacementRange: line)
            guard !words.isEmpty else {
                flush()
                onMergeUp(words, nil)
                return true
            }
            timer?.invalidate()
            timer = nil
            separatePictures()
            onMergeUp(words, items)
            return true
        }
        guard let above = held.first(where: { $0.location == line.location - 2 }) else { return false }
        // The writing line under a last block stays; an empty one elsewhere goes.
        if content.isEmpty, NSMaxRange(line) < textStorage.length {
            insertText("", replacementRange: line)
        }
        if let table = tables[above.block.blockId] {
            table.focusEdge(last: true, x: .greatestFiniteMagnitude)
        } else {
            setSelectedRange(NSRange(location: above.location, length: 1))
        }
        return true
    }

    /// An arrow that would stop on a table's line goes into its cells.
    fileprivate func enterTable(last: Bool, x: CGFloat) {
        let line = caretLine
        guard selectedRange().length == 0, let found = held.first(where: {
            $0.block is TableAttachment && NSLocationInRange($0.location, line)
        }) else { return }
        tables[found.block.blockId]?.focusEdge(last: last, x: x)
    }

    private func store(_ markdown: String, in table: TableAttachment) {
        guard let rowId, let store else { return }
        table.markdown = markdown
        table.widths = TableMarkdown.widths(markdown)
        do {
            try store.dispatch([.setTable(id: rowId, block: table.blockId, markdown: markdown)])
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    private func delete(_ table: TableAttachment) {
        guard let location = held.first(where: { $0.block === table })?.location else { return }
        window?.makeFirstResponder(self)
        insertText("", replacementRange: NSRange(location: location, length: 1))
        flush()
    }

    fileprivate func placeTables() {
        let blocks = held.compactMap { found in (found.block as? TableAttachment).map { (found.location, $0) } }
        for (id, view) in tables where !blocks.contains(where: { $0.1.blockId == id }) {
            view.removeFromSuperview()
            tables[id] = nil
        }
        guard !blocks.isEmpty, let manager = textLayoutManager, let content = manager.textContentManager
        else { return }
        manager.ensureLayout(for: manager.documentRange)
        for (location, table) in blocks {
            guard let at = content.location(content.documentRange.location, offsetBy: location),
                  let fragment = manager.textLayoutFragment(for: at),
                  let line = fragment.textLineFragments.first
            else { continue }
            let view = tables[table.blockId] ?? {
                let view = TableView()
                view.load(table.markdown)
                view.onChange = { [weak self, weak table] in
                    if let table { self?.store($0, in: table) }
                }
                view.onResize = { [weak self, weak table] in
                    if let table { self?.resize(table, to: $0) }
                }
                view.onExit = { [weak self, weak table] down, x in
                    if let table { self?.leave(table, down: down, x: x) }
                }
                view.onSpill = { [weak self, weak table] down, point in
                    if let table { self?.spill(table, down: down, to: point) }
                }
                view.onWidths = { [weak self, weak table] cells, widths in
                    guard let table else { return }
                    table.widths = widths
                    self?.resize(table, to: cells, force: true)
                }
                view.onDelete = { [weak self, weak table] in
                    if let table { self?.delete(table) }
                }
                view.onFocus = { [weak self, weak table] in
                    guard let self, let table, selectedRange().length > 0,
                          let at = held.first(where: { $0.block === table })?.location
                    else { return }
                    setSelectedRange(NSRange(location: at, length: 0))
                }
                tables[table.blockId] = view
                addSubview(view)
                return view
            }()
            view.load(table.markdown)
            view.covered = window?.firstResponder === self
                && NSLocationInRange(location, selectedRange())
            view.frame = NSRect(
                origin: NSPoint(
                    x: textContainerOrigin.x,
                    y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY
                ),
                size: table.size(forWidth: bounds.width)
            )
        }
    }
}

/// A picture inside the page text: it only reserves the room (full line width,
/// its own proportions); `PictureOverlay` draws it. Attachment views were
/// dropped by TextKit on relayout: pictures blinked and vanished while typing.
final class PictureAttachment: HeldBlock {
    let path: String
    let picture: NSImage?
    let isVideo: Bool
    /// The width the person gave it; 0 for its own size. Main thread only.
    nonisolated(unsafe) var width: CGFloat
    /// Where `width` is going, and what is stored.
    var target: CGFloat

    @MainActor
    init(block: PageBlock) {
        isVideo = block.kind == "video"
        width = CGFloat(block.width)
        target = CGFloat(block.width)
        path = block.path
        picture = TaskImages.thumbnail(block.path)
        super.init(data: nil, ofType: nil)
        blockId = block.id
        image = NSImage(size: NSSize(width: 1, height: 1))
        allowsTextAttachmentView = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// At its own proportions: the full width, narrower when that would make
    /// it taller than the cap. A resized one is as wide as it was made, the
    /// line permitting.
    nonisolated func size(forWidth available: CGFloat) -> CGSize {
        // A file that does not read still holds a place to be seen and removed.
        let size = picture.map(\.size) ?? CGSize(width: 16, height: 9)
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = width > 0
            ? min(width, available) / size.width
            : min(available / size.width, Layout.mediaMaxHeight / size.height)
        return CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        let width = max(1, proposedLineFragment.width - position.x)
        return CGRect(origin: .zero, size: size(forWidth: width))
    }
}

/// Draws the pictures over the text, rounded like the column's; the selected
/// ones get a ring and shake. Takes no clicks.
private final class PictureOverlay: NSView {
    weak var owner: PageBodyTextView?
    /// Videos whose player lies under this view.
    var playing: Set<String> = []
    /// The picture under the pointer and the one being resized show a handle.
    var hovered: String? { didSet { if hovered != oldValue { showHandle() } } }
    var pulling: String? { didSet { if pulling != oldValue { showHandle() } } }
    private var handled: String?
    private var handleAlpha: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    /// The handle is a view of its own, above the picture and the player.
    private let handleBar = ResizeHandle.makeBar()
    private var handleWhite = true
    private var handleTone: CGFloat = 1 {
        didSet { ResizeHandle.setTone(handleBar, handleTone) }
    }
    private var handleBlock: String?
    private var handleFrame: NSRect = .zero
    private var toneTimer: Timer?

    /// Reads the brightness under the bar and, when it has clearly turned,
    /// moves the bar to white or black.
    private func refreshTone() {
        guard let owner, let block = handleBlock, handleFrame.width > 0 else { return }
        let picture = owner.pictureFrames().first { $0.1.blockId == block }?.1.picture
        let unit = ResizeHandle.lookUnit(in: handleFrame, flipped: isFlipped)
        guard let luma = owner.handleLuma(block: block, unit: unit, picture: picture) else { return }
        let white = ResizeHandle.isWhite(forLuma: luma, was: handleWhite)
        guard white != handleWhite else { return }
        handleWhite = white
        Glide.value(self, "handleTone", from: handleTone, to: white ? 1 : 0, law: Motion.fast.eased) {
            [weak self] in self?.handleTone = min(max($0, 0), 1)
        }
    }

    private func showHandle() {
        let target = pulling ?? hovered
        if let target { handled = target }
        if target != nil, toneTimer == nil {
            // A video's frames change: look a few times a second, cheaply.
            toneTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTone() }
            }
        } else if target == nil {
            toneTimer?.invalidate()
            toneTimer = nil
        }
        Glide.value(
            self, "handleAlpha", from: handleAlpha, to: target == nil ? 0 : 1, law: Motion.fast.eased
        ) { [weak self] in self?.handleAlpha = min(max($0, 0), 1) }
    }
    /// Where a dragged picture would land.
    var dropY: CGFloat? {
        didSet {
            guard dropY != oldValue else { return }
            let law = PointSpring(spring: Motion.faster.bouncy1)
            if let dropY {
                if lineAlpha == 0 { lineY = dropY }
                Glide.value(self, "lineY", from: lineY, to: dropY, law: law) { [weak self] in
                    self?.lineY = $0
                }
            }
            Glide.value(
                self, "lineAlpha", from: lineAlpha, to: dropY == nil ? 0 : 1, law: Motion.faster.bouncy1
            ) { [weak self] in self?.lineAlpha = min(max($0, 0), 1) }
        }
    }
    private var lineY: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    private var lineAlpha: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    override var isFlipped: Bool { true }
    /// Only the play buttons take clicks; the rest goes to the text.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// The system's glass button over each video that stands still, as in
    /// the toolbar (owner 2026-12-21); dark glass over any picture, as the
    /// player's controls.
    private var buttons: [String: (button: GlassButton, picture: PictureAttachment)] = [:]

    func placeButtons(_ videos: [(PictureAttachment, NSRect)]) {
        for (block, entry) in buttons where !videos.contains(where: { $0.0.blockId == block }) {
            entry.button.removeFromSuperview()
            buttons[block] = nil
        }
        for (picture, rect) in videos {
            let button = buttons[picture.blockId]?.button ?? {
                let side = Layout.notePlayButtonSide
                let button = GlassButton(
                    frame: NSRect(x: 0, y: 0, width: side, height: side),
                    glyphs: [
                        .init(
                            content: .symbol(SymbolName.playFill),
                            size: Layout.notePlayGlyphSize,
                            color: .white,
                            frame: CGRect(x: side / 2, y: side / 2, width: 0, height: 0),
                            weight: .semibold
                        ),
                    ],
                    action: { [weak self] in self?.pressPlay(picture) }
                )
                button.appearance = NSAppearance(named: .darkAqua)
                // The preview's button is the player's centre button, one
                // and the same, with the player's hover ink (owner 2026-12-23).
                button.showsHoverShade = true
                button.setAccessibilityElement(true)
                button.setAccessibilityRole(.button)
                button.setAccessibilityLabel("Play")
                addSubview(button)
                return button
            }()
            buttons[picture.blockId] = (button, picture)
            let side = Layout.notePlayButtonSide
            button.frame = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        }
    }

    /// Opens the player: it takes this button over, shrinks it to its own
    /// centre control and swaps the sign to pause (owner 2026-12-21).
    private func pressPlay(_ picture: PictureAttachment) {
        let id = picture.blockId
        guard let button = buttons[id]?.button else {
            owner?.play(picture)
            return
        }
        buttons[id] = nil
        owner?.play(picture, from: button)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner, let context = NSGraphicsContext.current?.cgContext else { return }
        defer {
            if lineAlpha > 0 {
                Palette.accent.withAlphaComponent(lineAlpha).setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: 0, y: max(0, min(lineY - 1, bounds.height - 2)), width: bounds.width, height: 2),
                    xRadius: 1, yRadius: 1
                ).fill()
            }
        }
        let selection = owner.selectedRange()
        let focused = window?.firstResponder === owner
        for (location, attachment, rect) in owner.pictureFrames() {
            let playing = playing.contains(attachment.blockId)
            let selected = focused && NSLocationInRange(location, selection)
            // A cursor against the block rings it, without the shake.
            let beside = focused && selection.length == 0
                && (selection.location == location || selection.location == location + 1)
            context.saveGState()
            if selected, !playing {
                let angle = sin(CACurrentMediaTime() * 2 * .pi * 3) * min(0.008, 2 / rect.width)
                context.translateBy(x: rect.midX, y: rect.midY)
                context.rotate(by: angle)
                context.translateBy(x: -rect.midX, y: -rect.midY)
            }
            if !playing {
                NSGraphicsContext.saveGraphicsState()
                TaskImages.continuous(rect, Layout.imageRadius).addClip()
                Palette.imageBacking.setFill()
                rect.fill()
                attachment.picture?.draw(
                    in: rect, from: NSRect(origin: .zero, size: attachment.picture?.size ?? .zero),
                    operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
                )
                NSGraphicsContext.restoreGraphicsState()
            }
            if selected || beside {
                let ring = TaskImages.continuous(rect.insetBy(dx: 1.5, dy: 1.5), Layout.imageRadius - 1.5)
                ring.lineWidth = 3
                Palette.accent.setStroke()
                ring.stroke()
            }
            if attachment.blockId == handled { handleRect = rect }
            context.restoreGState()
        }
        placeHandle()
    }

    private var handleRect: NSRect?

    /// After a pass over the pictures: the bar stands on the one handled.
    private func placeHandle() {
        defer { handleRect = nil }
        if handleBar.superview == nil { addSubview(handleBar) }
        guard let rect = handleRect, handleAlpha > 0 else {
            handleBar.isHidden = true
            return
        }
        ResizeHandle.place(handleBar, on: rect)
        if handleBlock != handled || handleFrame != rect {
            handleBlock = handled
            handleFrame = rect
            refreshTone()
        }
        handleBar.alphaValue = handleAlpha
        handleBar.isHidden = false
    }
}

extension PageBodyTextView: PictureHost {
    func pictureSet(at point: NSPoint) -> (paths: [String], index: Int)? {
        let frames = pictureFrames()
        guard let index = frames.firstIndex(where: { $0.2.contains(point) }) else { return nil }
        return (frames.map(\.1.path), index)
    }

    var selectedPictures: (paths: [String], index: Int)? {
        let selection = selectedRange()
        let frames = pictureFrames()
        guard selection.length == 1,
              let index = frames.firstIndex(where: { $0.0 == selection.location })
        else { return nil }
        return (frames.map(\.1.path), index)
    }

    func pictureRect(for path: String) -> NSRect? {
        pictureFrames().first { $0.1.path == path }?.2
    }
}

/// The player of a video in the note. The wheel scrolls the note, and the
/// resize handle over its edge stays the text's.
/// The player over a video in the note: the system's `AVPlayer` renders the
/// frame, the controls are ours — glass buttons as in the toolbar (24 pt,
/// owner 2026-12-21) floating over the video: mute and speed above, play,
/// scrubbing and full screen below; a native slider with a white filled
/// track. Closing the player is the note's own business.
// CUSTOM-VIEW: no AppKit control plays a video under floating glass buttons;
// the frame is an `AVPlayerLayer`, the controls are native.
final class NotePlayer: NSView, NSWindowDelegate {
    private let player: AVPlayer
    private var timeObserver: Any?
    /// The rate the play button drives the video at: 1 or 0.5 (owner).
    private var speed: Float = 1

    private let playButton: GlassButton
    /// The preview held over the video until its first frame is ready to
    /// display; without it the swap from the preview blinks black
    /// (owner 2026-12-21).
    private var poster: NSImageView?
    private var readyObserver: NSKeyValueObservation?
    private let muteButton: GlassButton
    private let speedButton: GlassButton
    private let fullscreenButton: GlassButton
    /// Blur under the top and the bottom bar, strongest at the edge and fading
    /// into the picture (owner 2026-12-22).
    private let topBlur = NotePlayer.makeBlur(top: true)
    private let bottomBlur = NotePlayer.makeBlur(top: false)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let elapsed = NSTextField(labelWithString: "0:00")
    private let total = NSTextField(labelWithString: "0:00")
    /// The video reached its end; play starts it over.
    private var atEnd = false
    /// In the full-screen Space the controls are the app's usual 36 pt
    /// buttons all along the bottom (owner 2026-12-21).
    private var fullscreenMode = false
    /// Top and bottom rows ride out of the video while the pointer is away.
    private var controlsTop: [NSLayoutConstraint] = []
    private var controlsBottom: NSLayoutConstraint!
    private var controlsTopHidden: CGFloat = 0
    private var controlsTopVisible: CGFloat = 0
    private var controlsBottomHidden: CGFloat = 0
    private var controlsBottomVisible: CGFloat = 0
    private var layoutConstraints: [NSLayoutConstraint] = []
    private var revealed: CGFloat = 1
    private var revealTarget: CGFloat = 1
    private var settledInWindow = false

    /// Called once the video is back in the note, to lay it where its
    /// picture is now.
    var onReturn: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private var screenWindow: FullscreenPlayerWindow?
    private var home: (host: NSView, index: Int, frame: NSRect)?
    private var leavingFullscreen = false
    private var enteredNativeFullscreen = false
    private var pendingExit = false

    /// In its own native full-screen Space: the note keeps laying out
    /// underneath, but the frame here belongs to the screen.
    var isFullscreen: Bool { screenWindow != nil && !leavingFullscreen }
    /// Still owns the screen window while it animates out.
    var inScreenWindow: Bool { screenWindow != nil }

    /// The action buttons keep the mini player's size in every mode; play
    /// is always the preview's own 36 pt.
    private var chrome: CGFloat { fullscreenMode ? Layout.notePlayerFullscreenScale : 1 }
    private var buttonSide: CGFloat { Layout.notePlayerButtonSide * chrome }
    private var symbolGlyph: CGFloat { Layout.notePlayerButtonGlyph * chrome }
    private var speedGlyph: CGFloat { Layout.notePlayerSpeedGlyph * chrome }
    private var speedWidth: CGFloat { Layout.notePlayerSpeedWidth * chrome }
    private var bottomInsetNow: CGFloat {
        fullscreenMode ? Layout.notePlayerFullscreenBottomInset : Layout.notePlayerBottomInset
    }

    /// Play's side: big in the full-screen window, otherwise a share of the
    /// player's short side between the preview's 36 pt and a limit.
    private var playSide: CGFloat {
        if fullscreenMode { return Layout.notePlayerFullscreenPlaySide }
        let share = min(bounds.width, bounds.height) * Layout.notePlayShare
        return min(max(share, Layout.notePlayButtonSide), Layout.notePlayMaxSide)
    }
    private var shownPlaySide: CGFloat = Layout.notePlayButtonSide
    private var playName = SymbolName.pauseFill
    private var playWidthConstraint: NSLayoutConstraint?
    private var playHeightConstraint: NSLayoutConstraint?

    /// The centre button follows the size: its frame (or constraints) and
    /// its sign, the preview's 17 pt at 36.
    private func applyPlaySize() {
        let side = playSide
        guard abs(side - shownPlaySide) > 0.5 || playButton.frame.width != side else { return }
        shownPlaySide = side
        playWidthConstraint?.constant = side
        playHeightConstraint?.constant = side
        if !fullscreenMode, playButton.superview === self {
            playButton.frame = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        }
        playButton.setGlyphs([GlassButton.Glyph(
            content: .symbol(playName), size: side * Layout.notePlayGlyphSize / Layout.notePlayButtonSide,
            color: .white, frame: CGRect(x: side / 2, y: side / 2, width: 0, height: 0), weight: .semibold
        )])
    }

    private static func makeButton(
        _ content: GlassButton.GlyphContent, glyphSize: CGFloat, side: CGFloat, ghost: Bool = false,
        width: CGFloat? = nil
    ) -> GlassButton {
        let button = GlassButton(
            frame: NSRect(x: 0, y: 0, width: width ?? side, height: side),
            glyphs: [glyph(content, size: glyphSize, side: side, width: width)],
            style: ghost ? .flat(.clear) : .glass
        )
        if ghost {
            // Only the sign, no glass (owner 2026-12-22): the bar's blur
            // keeps it legible, a hair of shadow keeps it crisp.
            button.wantsLayer = true
            button.layer?.shadowColor = NSColor.black.cgColor
            button.layer?.shadowOpacity = 0.35
            button.layer?.shadowRadius = 2
            button.layer?.shadowOffset = .zero
        }
        // The hover is the inspector buttons' ink: a grey fill in a blend
        // mode, no glass (owner 2026-12-23). A bare sign's ink fills the
        // button; the glass one keeps its inset.
        button.showsHoverShade = true
        if ghost { button.hoverInset = 0 }
        // Dark glass whatever the theme or the video behind: the white
        // sign reads on it and no white tint comes through.
        button.appearance = NSAppearance(named: .darkAqua)
        return button
    }

    /// The speed reads in bold (owner 2026-12-23), the signs in semibold.
    private static func weight(of content: GlassButton.GlyphContent) -> NSFont.Weight {
        if case .text = content { return .bold }
        return .semibold
    }

    private static func makeBlur(top: Bool) -> NSVisualEffectView {
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.translatesAutoresizingMaskIntoConstraints = false
        return blur
    }

    /// The blur's reach: its bar plus the fade.
    private func blurHeights() -> (top: CGFloat, bottom: CGFloat) {
        let side = buttonSide
        let fade = Layout.notePlayerBlurFade
        let top = Layout.notePlayerBarInset + side + fade
        let bottom = fullscreenMode
            ? bottomInsetNow + side / 2 + 2 * side + 2 * Layout.notePlayerBarGap + fade
            : bottomInsetNow + side + fade
        return (top, bottom)
    }

    /// The frames, for the resize handle's tone: read a few times a second.
    private let frameOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    private var lastFrame: CVPixelBuffer?

    /// Mean brightness of a share of the picture (top-left origin), from the
    /// newest frame; nil before the first one.
    func luma(unit: CGRect) -> CGFloat? {
        let time = frameOutput.itemTime(forHostTime: CACurrentMediaTime())
        if frameOutput.hasNewPixelBuffer(forItemTime: time),
           let buffer = frameOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            lastFrame = buffer
        }
        guard let buffer = lastFrame else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var sum: CGFloat = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let x = min(width - 1, max(0, Int((unit.minX + unit.width * (CGFloat(column) + 0.5) / 8) * CGFloat(width))))
                let y = min(height - 1, max(0, Int((unit.minY + unit.height * (CGFloat(row) + 0.5) / 8) * CGFloat(height))))
                let pixel = base.advanced(by: y * stride + x * 4).assumingMemoryBound(to: UInt8.self)
                sum += 0.2126 * CGFloat(pixel[2]) + 0.7152 * CGFloat(pixel[1]) + 0.0722 * CGFloat(pixel[0])
            }
        }
        return sum / 64 / 255
    }

    private var elapsedLeading: NSLayoutConstraint?
    private var totalTrailing: NSLayoutConstraint?
    /// 0: every control; 1: only play and the progress bar. It moves smoothly
    /// as the player is resized past the threshold (owner 2026-12-23).
    private var compactness: CGFloat = 0
    private var compactTarget: CGFloat = 0
    private var compactKnown = false

    private func updateCompact() {
        // Before it has a size there is nothing to judge.
        guard bounds.width > 0, bounds.height > 0 else { return }
        let small = !fullscreenMode
            && (bounds.width < Layout.notePlayerCompactWidth || bounds.height < Layout.notePlayerCompactHeight)
        let target: CGFloat = small ? 1 : 0
        guard !compactKnown || target != compactTarget else { return }
        let first = !compactKnown
        compactKnown = true
        compactTarget = target
        if first || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            compactness = target
            applyCompact()
            return
        }
        Glide.value(self, "compactness", from: compactness, to: target, law: Motion.fast.eased) {
            [weak self] value in
            self?.compactness = min(max(value, 0), 1)
            self?.applyCompact()
        }
    }

    /// The time stamps slide out past the bar's edges so the progress takes
    /// the room; the buttons above and the top blur fade away.
    private func applyCompact() {
        let c = compactness
        let gap = Layout.notePlayerTrackGap
        elapsedLeading?.constant = Layout.notePlayerTimeInset - c * (elapsed.fittingSize.width + gap)
        totalTrailing?.constant = -Layout.notePlayerTimeInset + c * (total.fittingSize.width + gap)
        let kept = 1 - c
        for item in [muteButton, speedButton, fullscreenButton, elapsed, total] as [NSView] {
            item.alphaValue = kept
            item.isHidden = kept < 0.01
        }
        topBlur.alphaValue = revealed * kept
    }

    private var blurHeightConstraints: [NSLayoutConstraint] = []
    private var maskedHeights: (CGFloat, CGFloat) = (0, 0)

    /// A mask that is solid at the bar's edge and clear at the far end.
    private func fadeMask(height: CGFloat, solidAtTop: Bool) -> NSImage {
        NSImage(size: NSSize(width: 4, height: height), flipped: false) { rect in
            // A soft, long fall from the bar's edge, never full strength.
            let stops: [(CGFloat, CGFloat)] = [(0, 0.78), (0.2, 0.6), (0.45, 0.34), (0.7, 0.13), (0.88, 0.03), (1, 0)]
            let gradient = NSGradient(
                colors: stops.map { NSColor(white: 0, alpha: $0.1) }, atLocations: stops.map(\.0),
                colorSpace: .deviceGray
            )
            gradient?.draw(in: rect, angle: solidAtTop ? -90 : 90)
            return true
        }
    }

    private static func glyph(
        _ content: GlassButton.GlyphContent, size: CGFloat, side: CGFloat, width: CGFloat? = nil
    ) -> GlassButton.Glyph {
        .init(
            content: content, size: size, color: .white,
            frame: CGRect(x: (width ?? side) / 2, y: side / 2, width: 0, height: 0), weight: weight(of: content)
        )
    }

    /// `control` — the preview's own glass button (36 pt), which the player
    /// keeps as its centre play/pause.
    init(url: URL, control: GlassButton? = nil) {
        player = AVPlayer(url: url)
        player.currentItem?.add(frameOutput)
        let side = Layout.notePlayerButtonSide
        playButton = control ?? Self.makeButton(
            .symbol(SymbolName.pauseFill), glyphSize: Layout.notePlayGlyphSize,
            side: Layout.notePlayButtonSide
        )
        muteButton = Self.makeButton(
            .symbol(SymbolName.speakerOn), glyphSize: Layout.notePlayerButtonGlyph, side: side, ghost: true
        )
        speedButton = Self.makeButton(
            .text("0.5×"), glyphSize: Layout.notePlayerSpeedGlyph, side: side, ghost: true,
            width: Layout.notePlayerSpeedWidth
        )
        fullscreenButton = Self.makeButton(
            .symbol(SymbolName.fullscreenOn), glyphSize: Layout.notePlayerButtonGlyph, side: side, ghost: true
        )
        slider.isContinuous = true
        slider.trackFillColor = .white
        slider.controlSize = .small
        // The scrub stretches to the row's width; its own hug must not win
        // over the pull.
        slider.setContentHuggingPriority(NSLayoutConstraint.Priority(250), for: .horizontal)
        let stampFont = NSFont.monospacedDigitSystemFont(
            ofSize: Layout.notePlayerTimeGlyph, weight: .regular
        )
        for label in [elapsed, total] {
            label.font = stampFont
            label.textColor = .white
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        super.init(frame: .zero)
        wantsLayer = true
        let videoLayer = AVPlayerLayer()
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspect
        layer = videoLayer
        layer?.cornerRadius = Layout.imageRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        clipsToBounds = true
        // The first frame is not ready when the player appears: hold the
        // preview up until the layer can display, or the swap from the
        // preview blinks black (owner 2026-12-21).
        if let first = TaskImages.thumbnail(url.path) {
            let poster = NSImageView(image: first)
            poster.imageScaling = .scaleProportionallyUpOrDown
            poster.frame = bounds
            poster.autoresizingMask = [.width, .height]
            addSubview(poster, positioned: .below, relativeTo: nil)
            self.poster = poster
            readyObserver = videoLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    if let layer = self?.layer as? AVPlayerLayer, layer.isReadyForDisplay {
                        self?.dropPoster()
                    }
                }
            }
        }

        // The centre control is the preview's own button: its frame is
        // managed by `layout` in the note, by constraints in full screen.
        // Under every control, above the picture and its held preview.
        addSubview(topBlur)
        addSubview(bottomBlur)
        if playButton.superview == nil { addSubview(playButton) }
        playButton.appearance = NSAppearance(named: .darkAqua)
        for item in [muteButton, speedButton, fullscreenButton, slider, elapsed, total] {
            addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
        }
        installLayout()
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        playButton.setAccessibilityLabel("Play")
        muteButton.setAccessibilityLabel("Mute")
        speedButton.setAccessibilityLabel("Speed")
        fullscreenButton.setAccessibilityLabel("Full Screen")
        playButton.setAction { [weak self] in self?.togglePlay() }
        muteButton.setAction { [weak self] in self?.toggleMute() }
        speedButton.setAction { [weak self] in self?.toggleSpeed() }
        fullscreenButton.setAction { [weak self] in self?.toggleFullscreen() }
        slider.target = self
        slider.action = #selector(scrub)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(ended), name: .AVPlayerItemDidPlayToEndTime, object: player.currentItem
        )
        if let item = player.currentItem {
            Task { @MainActor in
                if let duration = try? await item.asset.load(.duration),
                   duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 {
                    slider.maxValue = duration.seconds
                    self.tick()
                }
            }
        }
        applyReveal()
    }

    /// Lays the controls out for the note player (buttons over the top and
    /// bottom edges) or for the full-screen Space: play stays centred on the
    /// video, the mini-player buttons stand over the scrub, and the scrub —
    /// time, track, time — is centred below them, as wide as the editor in
    /// the sidebar (owner 2026-12-21).
    private func installLayout() {
        NSLayoutConstraint.deactivate(layoutConstraints)
        layoutConstraints = []
        let side = buttonSide
        let inset = Layout.notePlayerBarInset
        let timeInset = Layout.notePlayerTimeInset
        let bottomInset = bottomInsetNow
        let gap = Layout.notePlayerBarGap
        let trackGap = Layout.notePlayerTrackGap
        elapsedLeading = nil
        totalTrailing = nil
        let heights = blurHeights()
        blurHeightConstraints = [
            topBlur.heightAnchor.constraint(equalToConstant: heights.top),
            bottomBlur.heightAnchor.constraint(equalToConstant: heights.bottom),
        ]
        var constraints: [NSLayoutConstraint] = blurHeightConstraints + [
            topBlur.topAnchor.constraint(equalTo: topAnchor),
            topBlur.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBlur.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBlur.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomBlur.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBlur.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        topBlur.maskImage = fadeMask(height: heights.top, solidAtTop: true)
        // The full-screen window has the blur under the scrub only.
        topBlur.isHidden = fullscreenMode
        bottomBlur.maskImage = fadeMask(height: heights.bottom, solidAtTop: false)
        if fullscreenMode {
            let playWidth = playButton.widthAnchor.constraint(equalToConstant: playSide)
            let playHeight = playButton.heightAnchor.constraint(equalToConstant: playSide)
            playWidthConstraint = playWidth
            playHeightConstraint = playHeight
            playButton.translatesAutoresizingMaskIntoConstraints = false
            controlsTop = []
            // The scrub row rides out under the bottom edge; the buttons
            // over it go with it.
            let visible = -(bottomInset + side / 2)
            let hidden = 2 * side + gap + bottomInset
            let scrub = slider.centerYAnchor.constraint(equalTo: bottomAnchor, constant: visible)
            controlsBottom = scrub
            controlsBottomHidden = hidden
            controlsBottomVisible = visible
            controlsTopHidden = 0
            controlsTopVisible = 0
            constraints += [
                // Play stays centred, the preview's own 36 pt button.
                playButton.centerXAnchor.constraint(equalTo: centerXAnchor),
                playButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                playWidth, playHeight,
                // Time, track, time: centred, as wide as the editor in the
                // sidebar (`paneContentMaxWidth`).
                slider.centerXAnchor.constraint(equalTo: centerXAnchor),
                scrub,
                slider.widthAnchor.constraint(lessThanOrEqualToConstant: Layout.paneContentMaxWidth),
                slider.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * inset),                elapsed.trailingAnchor.constraint(equalTo: slider.leadingAnchor, constant: -trackGap),
                elapsed.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
                total.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: trackGap),
                total.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
                // Sound, speed and full screen together over the scrub, the
                // mini player's 24 pt buttons.
                muteButton.trailingAnchor.constraint(equalTo: speedButton.leadingAnchor, constant: -gap),
                muteButton.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -gap),
                muteButton.widthAnchor.constraint(equalToConstant: side),
                muteButton.heightAnchor.constraint(equalToConstant: side),
                speedButton.centerXAnchor.constraint(equalTo: centerXAnchor),
                speedButton.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -gap),
                speedButton.widthAnchor.constraint(equalToConstant: speedWidth),
                speedButton.heightAnchor.constraint(equalToConstant: side),
                fullscreenButton.leadingAnchor.constraint(equalTo: speedButton.trailingAnchor, constant: gap),
                fullscreenButton.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -gap),
                fullscreenButton.widthAnchor.constraint(equalToConstant: side),
                fullscreenButton.heightAnchor.constraint(equalToConstant: side),
            ]
            // The scrub is as wide as the editor in the sidebar: it fills
            // the width with the side insets and stops at the maximum. The
            // pull stays under the window's own stay-put priority: a stronger
            // one makes the flying window grow to fit the scrub.
            let wide = slider.widthAnchor.constraint(equalToConstant: Layout.paneContentMaxWidth)
            wide.priority = NSLayoutConstraint.Priority(rawValue: 499)
            constraints.append(wide)
        } else {
            playButton.translatesAutoresizingMaskIntoConstraints = true
            let topVisible = inset
            let topHidden = -(side + inset)
            let bottomVisible = -(bottomInset + side / 2)
            let bottomHidden = bottomInset + side / 2
            controlsTopHidden = topHidden
            controlsTopVisible = topVisible
            controlsBottomHidden = bottomHidden
            controlsBottomVisible = bottomVisible
            // Above: the sound and the speed at the left, full screen at
            // the right; they ride out over the top edge when the pointer
            // leaves.
            let muteTop = muteButton.topAnchor.constraint(equalTo: topAnchor, constant: topVisible)
            let speedTop = speedButton.topAnchor.constraint(equalTo: topAnchor, constant: topVisible)
            let fullTop = fullscreenButton.topAnchor.constraint(equalTo: topAnchor, constant: topVisible)
            controlsTop = [muteTop, speedTop, fullTop]
            // Below: the played time, the track, the whole time; they ride
            // out under the bottom edge when the pointer leaves.
            let elapsedCenter = elapsed.centerYAnchor.constraint(equalTo: bottomAnchor, constant: bottomVisible)
            controlsBottom = elapsedCenter
            let elapsedLeading = elapsed.leadingAnchor.constraint(equalTo: leadingAnchor, constant: timeInset)
            let totalTrailing = total.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -timeInset)
            self.elapsedLeading = elapsedLeading
            self.totalTrailing = totalTrailing
            constraints += [
                muteButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                muteTop,
                muteButton.widthAnchor.constraint(equalToConstant: side),
                muteButton.heightAnchor.constraint(equalToConstant: side),
                speedButton.leadingAnchor.constraint(equalTo: muteButton.trailingAnchor, constant: gap),
                speedTop,
                speedButton.widthAnchor.constraint(equalToConstant: speedWidth),
                speedButton.heightAnchor.constraint(equalToConstant: side),
                fullscreenButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                fullTop,
                fullscreenButton.widthAnchor.constraint(equalToConstant: side),
                fullscreenButton.heightAnchor.constraint(equalToConstant: side),
                elapsedLeading,
                elapsedCenter,
                slider.leadingAnchor.constraint(equalTo: elapsed.trailingAnchor, constant: trackGap),
                slider.centerYAnchor.constraint(equalTo: elapsed.centerYAnchor),
                total.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: trackGap),
                totalTrailing,
                total.centerYAnchor.constraint(equalTo: elapsed.centerYAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        layoutConstraints = constraints
        applyCompact()
    }

    private func setFullscreenMode(_ on: Bool) {
        guard fullscreenMode != on else { return }
        fullscreenMode = on
        // In the screen window the window's own corners clip the picture;
        // keeping the note's 8 pt rounding there showed two radii at once
        // (owner 2026-12-22).
        layer?.cornerRadius = on ? 0 : Layout.imageRadius
        // AppKit has no medium: the step above small is the regular size.
        slider.controlSize = on ? .regular : .small
        if !on { playWidthConstraint = nil; playHeightConstraint = nil }
        installLayout()
        applyGlyphSizes()
        applyPlaySize()
        applyReveal()
        needsLayout = true
    }

    /// The signs follow the button size: the mini player's everywhere now,
    /// play keeps the preview's own 17.
    private func applyGlyphSizes() {
        setGlyph(
            muteButton,
            .symbol(player.isMuted ? SymbolName.speakerOff : SymbolName.speakerOn),
            symbolGlyph
        )
        setGlyph(speedButton, .text(speed == 1 ? "1×" : "0.5×"), speedGlyph)
        let stamps = NSFont.monospacedDigitSystemFont(ofSize: Layout.notePlayerTimeGlyph * chrome, weight: .regular)
        elapsed.font = stamps
        total.font = stamps
        setGlyph(
            fullscreenButton,
            .symbol(fullscreenMode ? SymbolName.fullscreenOff : SymbolName.fullscreenOn),
            symbolGlyph
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !settledInWindow else { return }
        settledInWindow = true
        let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        revealTarget = inside ? 1 : 0
        revealed = revealTarget
        applyReveal()
    }

    override func mouseEntered(with event: NSEvent) {
        revealControls(true)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        revealControls(false)
        onHover?(false)
    }

    /// Rides the top and bottom rows in over the video or out past its
    /// edges (owner 2026-12-21: away unless the pointer is on the player).
    private func revealControls(_ shown: Bool) {
        // The window is still flying into its Space: no controls until it
        // has landed (owner 2026-12-21).
        guard !fullscreenMode || enteredNativeFullscreen else { return }
        let target: CGFloat = shown ? 1 : 0
        guard target != revealTarget else { return }
        revealTarget = target
        Glide.value(self, "controlsReveal", from: revealed, to: target, law: Motion.fast.eased) {
            [weak self] value in
            guard let self else { return }
            revealed = min(max(value, 0), 1)
            applyReveal()
        }
    }

    private func applyReveal() {
        for constraint in controlsTop {
            constraint.constant = controlsTopHidden + (controlsTopVisible - controlsTopHidden) * revealed
        }
        controlsBottom.constant = controlsBottomHidden + (controlsBottomVisible - controlsBottomHidden) * revealed
        // The blur under the bars goes with them (owner 2026-12-22).
        topBlur.alphaValue = revealed * (1 - compactness)
        bottomBlur.alphaValue = revealed
        // The centre control goes with them (owner 2026-12-21).
        playButton.alphaValue = revealed
        playButton.isHidden = revealed < 0.01
        layoutSubtreeIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, isFullscreen {
            leaveFullscreen()
        } else {
            super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        ResizeHandle.zone(frame).contains(point) ? nil : super.hitTest(point)
    }

    override func layout() {
        super.layout()
        updateCompact()
        if !fullscreenMode, playButton.superview === self {
            let side = playSide
            playButton.frame = NSRect(
                x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side
            )
        }
        applyPlaySize()
    }

    /// Takes the preview's button as the centre control exactly as it is —
    /// the same object, 36 pt glass, hover inset and sign size; only the sign
    /// swaps to pause (owner 2026-12-21: do not shrink, change or redraw the
    /// button).
    func take(_ control: GlassButton?) {
        guard let control, control === playButton, control.superview !== self else { return }
        control.removeFromSuperview()
        addSubview(control)
        // In the player the centre button has the same hover ink as the rest
        // (owner 2026-12-23).
        control.showsHoverShade = true
        let side = Layout.notePlayButtonSide
        control.frame = NSRect(
            x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side
        )
        control.setAccessibilityLabel("Pause")
        swapPlayGlyph(to: SymbolName.pauseFill)
        needsLayout = true
    }

    /// Starts playing (the owner asked for the video to open playing).
    func go() { player.rate = speed }

    /// The video's own frame is on screen: the held preview gives way to it.
    private func dropPoster() {
        guard let poster else { return }
        self.poster = nil
        readyObserver = nil
        Glide.alpha(poster, to: 0, law: Motion.fast.eased) { poster.removeFromSuperview() }
    }

    /// Stops the playback and detaches from the timeline; the view itself
    /// goes away with its owner.
    func shut() {
        if screenWindow != nil { closeScreenWindow() }
        player.pause()
        readyObserver = nil
        poster?.removeFromSuperview()
        poster = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    private func togglePlay() {
        if player.rate == 0 {
            if atEnd {
                atEnd = false
                player.seek(to: .zero)
            }
            player.rate = speed
            swapPlayGlyph(to: SymbolName.pauseFill)
            playButton.setAccessibilityLabel("Pause")
        } else {
            player.pause()
            swapPlayGlyph(to: SymbolName.playFill)
            playButton.setAccessibilityLabel("Play")
        }
    }

    /// Swaps the centre sign the app's own way (`IconSwap`): the old one
    /// shrinks away into a blur while the new one grows.
    private func swapPlayGlyph(to name: String) {
        playName = name
        let configuration = NSImage.SymbolConfiguration(
            pointSize: shownPlaySide * Layout.notePlayGlyphSize / Layout.notePlayButtonSide, weight: .semibold
        ).applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration),
              let glyph = playButton.glyphView() as? NSImageView
        else { return }
        IconSwap.swap(glyph, to: image)
        playButton.relayoutGlyphs()
    }

    private func setGlyph(_ button: GlassButton, _ content: GlassButton.GlyphContent, _ size: CGFloat) {
        let side = buttonSide
        // The speed's button is wider: its text is centred on it.
        let across = button === speedButton ? speedWidth : side
        let glyph = GlassButton.Glyph(
            content: content, size: size, color: .white,
            frame: CGRect(x: across / 2, y: side / 2, width: 0, height: 0), weight: Self.weight(of: content)
        )
        // The sign or the words change with the system's own transition.
        let rate: Double? = {
            if case .text(let text) = content { return text.hasPrefix("0.5") ? 0.5 : 1 }
            return nil
        }()
        // The sound's sign swaps the app's own way, scale and blur
        // (`IconSwap`); the speed's digits roll as the system's text does.
        button.transitionGlyph(
            to: glyph, duration: Motion.Time.fast,
            swapSymbol: button === muteButton ? { IconSwap.swap($0, to: $1) } : nil,
            numeric: button === speedButton ? rate : nil
        )
    }

    private func toggleMute() {
        player.isMuted.toggle()
        setGlyph(
            muteButton,
            .symbol(player.isMuted ? SymbolName.speakerOff : SymbolName.speakerOn),
            symbolGlyph
        )
    }

    private func toggleSpeed() {
        speed = speed == 1 ? 0.5 : 1
        if player.rate != 0 { player.rate = speed }
        setGlyph(speedButton, .text(speed == 1 ? "1×" : "0.5×"), speedGlyph)
    }

    /// The video goes full screen in a window of its own, into its own
    /// native Space; the same button (or Esc) puts it back into the note.
    private func toggleFullscreen() {
        guard !leavingFullscreen else { return }
        if isFullscreen {
            leaveFullscreen()
        } else {
            enterFullscreen()
        }
    }

    private func enterFullscreen() {
        guard let window, let host = superview,
              let index = host.subviews.firstIndex(of: self), screenWindow == nil else { return }
        home = (host, index, frame)
        // The screen window takes the picture's own place first, so the
        // native full-screen flight starts from the picture, not from an
        // edge (owner 2026-12-21: born where the video is; toggling before
        // the window server has shown it grows from the screen's
        // bottom-left). The picture's own rect, not the whole view: the
        // video may letterbox inside the block (owner 2026-12-21).
        let video = layer as? AVPlayerLayer
        let shown = video?.videoRect ?? .zero
        let picture = shown.width > 0 && shown.height > 0
            ? NSRect(
                x: bounds.midX - shown.width / 2, y: bounds.midY - shown.height / 2,
                width: shown.width, height: shown.height
            )
            : bounds
        let origin = window.convertToScreen(convert(picture, to: nil))
        let win = FullscreenPlayerWindow(
            contentRect: origin,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        win.isReleasedWhenClosed = false
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.backgroundColor = .black
        win.collectionBehavior.insert(.fullScreenPrimary)
        win.delegate = self
        let stage = NSView(frame: NSRect(origin: .zero, size: origin.size))
        stage.wantsLayer = true
        stage.layer?.backgroundColor = NSColor.black.cgColor
        stage.autoresizingMask = [.width, .height]
        win.contentView = stage
        removeFromSuperview()
        autoresizingMask = [.width, .height]
        stage.addSubview(self)
        frame = stage.bounds
        screenWindow = win
        leavingFullscreen = false
        enteredNativeFullscreen = false
        pendingExit = false
        setFullscreenMode(true)
        // Nothing but the picture flies: the controls ride in after the
        // window has landed in its Space (owner 2026-12-21).
        revealed = 0
        revealTarget = 0
        applyReveal()
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(self)
        enterNativeFullscreen(win, since: Date())
    }

    private func enterNativeFullscreen(_ win: FullscreenPlayerWindow, since start: Date) {
        guard win === screenWindow else { return }
        if leavingFullscreen {
            bringBackHome(closeWindow: true)
            return
        }
        if win.occlusionState.contains(.visible) || Date().timeIntervalSince(start) > 0.5 {
            win.toggleFullScreen(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self, weak win] in
            guard let self, let win else { return }
            self.enterNativeFullscreen(win, since: start)
        }
    }

    private func leaveFullscreen() {
        guard let win = screenWindow, !leavingFullscreen else { return }
        leavingFullscreen = true
        if enteredNativeFullscreen {
            win.toggleFullScreen(nil)
        } else {
            pendingExit = true
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === screenWindow else { return }
        enteredNativeFullscreen = true
        // Landed: the controls ride in if the pointer is over the picture.
        let inside = bounds.contains(convert(win.mouseLocationOutsideOfEventStream, from: nil))
        revealControls(inside)
        win.makeFirstResponder(self)
        if pendingExit {
            pendingExit = false
            win.toggleFullScreen(nil)
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === screenWindow else { return }
        bringBackHome(closeWindow: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === screenWindow else { return }
        bringBackHome(closeWindow: false)
    }

    private func bringBackHome(closeWindow: Bool) {
        guard let win = screenWindow, let home else { return }
        screenWindow = nil
        self.home = nil
        leavingFullscreen = false
        enteredNativeFullscreen = false
        pendingExit = false
        removeFromSuperview()
        autoresizingMask = []
        if home.index < home.host.subviews.count {
            home.host.addSubview(self, positioned: .below, relativeTo: home.host.subviews[home.index])
        } else {
            home.host.addSubview(self)
        }
        frame = home.frame
        setFullscreenMode(false)
        needsLayout = true
        win.delegate = nil
        if closeWindow { win.close() }
        // The note may have moved or resized while the video was away.
        onReturn?()
    }

    /// The note is going away (or the player is) while on screen: close the
    /// screen window at once.
    private func closeScreenWindow() {
        guard let win = screenWindow else { return }
        screenWindow = nil
        home = nil
        leavingFullscreen = false
        enteredNativeFullscreen = false
        pendingExit = false
        win.delegate = nil
        removeFromSuperview()
        autoresizingMask = []
        win.close()
    }

    @objc private func scrub() {
        let value = slider.doubleValue
        guard value.isFinite else { return }
        player.seek(to: CMTime(seconds: value, preferredTimescale: 600))
        stamp()
    }

    @objc private func ended() {
        atEnd = true
        swapPlayGlyph(to: SymbolName.playFill)
        playButton.setAccessibilityLabel("Play")
    }

    /// Pulls the slider and the stamp along the playback.
    private func tick() {
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        slider.doubleValue = min(max(current, 0), slider.maxValue)
        stamp()
    }

    private func stamp() {
        elapsed.stringValue = clock(slider.doubleValue)
        total.stringValue = clock(slider.maxValue)
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

/// A borderless window can take the keyboard, so Esc returns the video to
/// the note.
private final class FullscreenPlayerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Sizes the body text inside the pane's stack: width from the layout, height
/// from the text.
private final class PageBodyHost: NSView {
    let text: PageBodyTextView

    var rowId: String? { text.rowId }

    init(store: BoardStore, taskId: String) {
        text = PageBodyTextView.make(store: store, taskId: taskId)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NotificationCenter.default.addObserver(
            self, selector: #selector(textChanged), name: NSText.didChangeNotification, object: text
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    fileprivate var textHeight: CGFloat {
        guard let manager = text.textLayoutManager else { return Typography.taskLineHeight }
        manager.ensureLayout(for: manager.documentRange)
        // Where the last line ends (`usageBounds` never shrinks).
        manager.ensureLayout(for: manager.documentRange)
        var height: CGFloat = 0
        manager.enumerateTextLayoutFragments(
            from: manager.documentRange.endLocation, options: [.reverse, .ensuresLayout]
        ) { fragment in
            height = ceil(fragment.layoutFragmentFrame.maxY)
            return false
        }
        // The empty last line has no fragment of its own.
        if text.string.hasSuffix("\n") { height += Typography.taskLineHeight }
        return max(Typography.taskLineHeight * 3, height)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: textHeight)
    }

    @objc private func textChanged() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        // The editor makes room for the note anew.
        superview?.needsLayout = true
    }

    override func layout() {
        super.layout()
        // Width first: the height depends on where the lines wrap.
        text.setFrameSize(NSSize(width: bounds.width, height: text.frame.height))
        text.frame = NSRect(x: 0, y: 0, width: bounds.width, height: textHeight)
        invalidateIntrinsicContentSize()
    }

    func reload() {
        text.reload()
        textChanged()
    }
}

/// Sizes the page editor inside the pane's stack: the width comes from the
/// layout, the height from the text.
private final class PageEditorHost: NSView {
    let editor: ColumnTextView

    init(editor: ColumnTextView) {
        self.editor = editor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.autoresizingMask = []
        addSubview(editor)
        editor.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(editorResized), name: NSView.frameDidChangeNotification,
            object: editor
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(editor.frame.height, Typography.detailTitleLineHeight))
    }

    /// The note, laid over the room the editor leaves under its title. A
    /// sibling of the editor, so none of the note's keys reach the task's.
    var note: PageBodyHost? {
        didSet {
            guard let note, note.superview !== self else { return }
            note.translatesAutoresizingMaskIntoConstraints = true
            addSubview(note)
            needsLayout = true
        }
    }

    @objc private func editorResized() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        editor.updateSize(width: bounds.width, viewportHeight: 1)
        if let note, bounds.width > 1 {
            // Width first: the height depends on where the lines wrap.
            let edge = ColumnTextView.pageEdge, width = bounds.width - 2 * edge
            note.frame.size.width = width
            let height = note.textHeight
            editor.noteHeight = height
            note.frame = NSRect(x: edge, y: editor.noteTop(), width: width, height: height)
        }
        invalidateIntrinsicContentSize()
    }

    func reload() {
        editor.apply(rows: editor.fetchRows())
        needsLayout = true
    }
}

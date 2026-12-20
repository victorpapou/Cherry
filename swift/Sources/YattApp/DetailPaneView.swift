import AVKit
import AppKit
import SwiftUI
import Quartz
import YattFFIBindings
import YattUI

/// Inspector content below the pane's own titlebar strip: the selected task
/// as an editable page (title, subtasks) and its pictures below.
///
/// The text is the column's own editor in page mode, so typing behaves the
/// same in both places.
final class DetailPaneView: NSView {
    private let contentStack = NSStackView()
    let scrollView = PaneScrollView()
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
    /// The page's margin at the sides: a note window stands it under its
    /// lights (owner 2026-12-14).
    var sideInset = Layout.paneContentX {
        didSet {
            sides[0].constant = -2 * sideInset
            sides[1].constant = -2 * sideInset
        }
    }
    private var sides: [NSLayoutConstraint] = []
    /// The top of a note window: the page melts away under the lights.
    var fadeTop: CGFloat = 0
    /// The fade stands above the page's own top, `fadeTop` high and still.
    var bleeds = false
    private let topFade = CAGradientLayer()

    private let pinned = PinnedCheck()
    private static let checkSide = Layout.titlebarItemSize
    /// Where the box's row starts; a note window's starts after its lights.
    var barLead: CGFloat?
    /// The main window's bar has a button of its own for the tick: told the
    /// task's state, `nil` with no task (owner 2026-12-20: the very button
    /// «?» is, which the bar lets hover and press).
    var barCheck: ((Bool?) -> Void)?

    func tickTitle() {
        page?.editor.tickTitle()
        placeCheck()
    }
    /// Where the task's checkbox stands in the bar.
    private var boxX: CGFloat { barLead ?? sideInset }
    var barEnd: CGFloat { boxX + Self.checkSide }
    var onScrolled: (() -> Void)?

    /// The title's first line has gone up under a header `height` tall.
    func titleGone(under height: CGFloat) -> Bool {
        guard let editor = page?.editor else { return false }
        let foot = NSPoint(x: 0, y: editor.textContainerOrigin.y + Typography.detailTitleLineHeight)
        return editor.convert(foot, to: self).y > bounds.maxY - height
    }

    @objc private func scrolledPage() {
        placeCheck()
        fadeHead()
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

    /// The checkbox always stands in the bar (owner 2026-12-20).
    private func placeCheck() {
        guard let editor = page?.editor, editor.titleCheckRect() != nil else {
            pinned.isHidden = true
            barCheck?(nil)
            return
        }
        if let barCheck {
            pinned.isHidden = true
            barCheck(editor.titleDone)
            return
        }
        let side = Self.checkSide
        pinned.editor = editor
        pinned.isHidden = false
        pinned.frame = NSRect(x: boxX, y: stickMid - side / 2, width: side, height: side)
        pinned.dress()
    }

    private static let fadeRamp: CGFloat = 32

    private func fadeHead() {
        guard fadeTop > 0, scrollView.bounds.height > fadeTop else { return }
        scrollView.wantsLayer = true
        if bleeds {
            // The page shows above the scroll view, up to the window's edge,
            // while the scroll view itself stays clear of the bar: run under
            // it, the system lays a plate and a line there.
            scrollView.clipsToBounds = false
            scrollView.contentView.clipsToBounds = false
            scrollView.layer?.masksToBounds = false
            scrollView.contentView.layer?.masksToBounds = false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let above = bleeds ? fadeTop : 0
        var frame = scrollView.bounds
        frame.size.height += above
        if scrollView.isFlipped { frame.origin.y -= above }
        topFade.frame = frame
        // At rest nothing that stands on the page is touched; the fade
        // grows to its full depth as the page goes up under the lights.
        let inset = scrollView.contentInsets.top
        let up = max(0, scrolled)
        // Gone under the bar, so it never reads together with what is there.
        let solid = bleeds ? fadeTop : min(fadeTop, inset + up)
        let clear = max(0, solid - Self.fadeRamp)
        // The scroll view is flipped: 0 is its head.
        topFade.startPoint = CGPoint(x: 0.5, y: 0)
        topFade.endPoint = CGPoint(x: 0.5, y: 1)
        // Eased all the way: no edge where it starts or ends (owner
        // 2026-12-14: «плавно размажь»).
        let height = frame.height
        let steps = (0...8).map { CGFloat($0) / 8 }
        topFade.colors = steps.map { NSColor.black.withAlphaComponent($0 * $0 * (3 - 2 * $0)).cgColor }
            + [NSColor.black.cgColor]
        topFade.locations = steps.map { NSNumber(value: Double((clear + (solid - clear) * $0) / height)) } + [1]
        scrollView.layer?.mask = topFade
        CATransaction.commit()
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
            guard shown.props != props else { return }
            shown.host.rootView = propsView(props, taskId: taskId, store: store)
            editor.propsHeight = props.height
            shownProps = (props, shown.host, taskId)
        } else {
            let host = NSHostingView(rootView: propsView(props, taskId: taskId, store: store))
            editor.propsHeight = props.height
            editor.props = host
            shownProps = (props, host, taskId)
        }
    }

    private weak var propsStore: BoardStore?

    private func propsView(_ props: TaskProps, taskId: String, store: BoardStore) -> TaskPropsView {
        func send(_ command: (String) -> Command) {
            guard let id = Self.rowId(store, taskId) else { return }
            page?.editor.flushPendingRename()
            do { try store.dispatch([command(id)]) } catch { NSSound.beep() }
        }
        return TaskPropsView(
            props: props,
            move: { column in send { .move(ids: [$0], to: column, after: nil) } },
            setDue: { date in send { .setDue(id: $0, due: date.map(TaskProps.day.string(from:))) } },
            openParent: { [weak self] id in
                self?.openTask(id)
            }
        )
    }

    /// The way to a task from the top of its tree, itself last.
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
        guard let text = bodyEditor, text.convert(event.locationInWindow, from: nil).y > text.bounds.maxY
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
        super.layout()
        placeCheck()
        fadeHead()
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
        // Placed again whenever the page scrolls or takes a new size.
        scrollView.contentView.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, scrollView.contentView as NSView),
                               (NSView.frameDidChangeNotification, document)] {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolledPage), name: name, object: object)
        }
        // As wide as the pane allows, up to the cap.
        let fill = contentStack.widthAnchor.constraint(
            equalTo: document.widthAnchor, constant: -2 * Layout.paneContentX
        )
        // Below the window's own "stay put" (500), or the window would shrink
        // to the cap.
        fill.priority = NSLayoutConstraint.Priority(490)
        let cap = contentStack.widthAnchor.constraint(
            lessThanOrEqualTo: document.widthAnchor, constant: -2 * Layout.paneContentX
        )
        scrollView.swipe = PaneSwipe(pane: self, page: scrollView)
        sides = [fill, cap]
        contentStack.topAnchor.constraint(equalTo: document.topAnchor).isActive = true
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
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: Layout.paneContentMaxWidth),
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
            if !before.isEmpty, after.starts(with: before) { push(1) }
            else if !after.isEmpty, before.starts(with: after) { push(-1) }
        }
        if !sameTask { body?.text.flush() }
        contentStack.arrangedSubviews.filter { !sameTask || ($0 !== page && $0 !== body) }.forEach {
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
            placeCheck()
            return
        }
        let host = page ?? PageEditorHost(
            editor: ColumnTextView(column: column, store: store, pageTaskId: taskId)
        )
        page = host
        if host.superview == nil {
            contentStack.insertArrangedSubview(host, at: 0)
            host.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        propsStore = store
        refreshProps()
        host.reload()
        host.editor.onOpenRow = { [weak self] id in self?.openTask(id) }
        // The way walked down is kept, to step forward along it again; a
        // task taken out of it is dropped.
        if !trail.starts(with: new) { trail = new }
        if trail.count > new.count, Self.path(trail[new.count], store) != Array(trail.prefix(new.count + 1)) {
            trail = new
        }
        lastPath = new
        placeCheck()
        // The body is its own section after the subtasks.
        contentStack.setCustomSpacing(24, after: host)

        // The page body (text with pictures), under the subtasks.
        let bodyHost = body ?? PageBodyHost(store: store, taskId: taskId)
        body = bodyHost
        if bodyHost.superview == nil {
            contentStack.insertArrangedSubview(bodyHost, at: 1)
            bodyHost.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        bodyHost.reload()
        host.editor.onMoveDownPastEnd = { [weak bodyHost] x in
            guard let text = bodyHost?.text else { return }
            text.window?.makeFirstResponder(text)
            text.placeCaret(windowX: x, lastLine: false)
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

        host.editor.onEscape = { [weak self] in self?.onEscape?() }
        host.editor.onTick = { [weak self] taskId, change in
            guard let onTick = self?.onTick else { return change() }
            onTick(taskId, change)
        }
        bodyHost.text.onEscape = { [weak self] in self?.onEscape?() }
        if !sameTask { scrollToTop() }
        layoutSubtreeIfNeeded()
        scrolledPage()
    }

    /// The pages move side by side and fade on the way, deeper from the right and back from the left (owner 2026-12-20,
    /// Radian's settings). Called before the page changes.
    private func push(_ way: CGFloat) {
        guard way != 0, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        scrollView.wantsLayer = true
        // The system holds the old page's picture: drawn by hand, its
        // SwiftUI rows take the wrong inks.
        let turn = CATransition()
        turn.type = .push
        turn.subtype = way > 0 ? .fromRight : .fromLeft
        turn.duration = Motion.Time.normal
        turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        scrollView.layer?.add(turn, forKey: "pageTurn")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Motion.Time.normal
        scrollView.layer?.add(fade, forKey: "pageFade")
    }

    /// The page editor, for tests.
    var pageEditor: ColumnTextView? { page?.editor }
    var bodyEditor: PageBodyTextView? { body?.text }
}

/// The page's big checkbox, held at the head of the note.
// CUSTOM-VIEW: the same hand-drawn checkbox as in the text lines, which
// cannot stay put inside the scrolling text view.
final class PinnedCheck: NSButton, PointerZones {
    weak var editor: ColumnTextView?

    init() {
        super.init(frame: .zero)
        bezelStyle = .glass
        borderShape = .circle
        controlSize = .extraLarge
        title = ""
        imagePosition = .imageOnly
        contentTintColor = .white
        target = self
        action = #selector(pressed)
        // The same grey under the pointer as «?» and its neighbours.
        let shade = HoverShade()
        shade.frame = bounds
        shade.autoresizingMask = [.width, .height]
        addSubview(shade)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// In the main window's bar, where no editor is at hand.
    var press: (() -> Void)?

    /// The task's tick as the glass wears it: the accent and a mark, or bare.
    func dress() { dress(done: editor?.titleDone ?? false) }

    func dress(done: Bool) {
        bezelColor = done ? Palette.checkboxOn : nil
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .bold)
            // In the mark itself: the glass paints a template black.
            .applying(.init(paletteColors: [Palette.checkmark]))
        image = done
            ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(config)
            : NSImage(size: NSSize(width: 1, height: 1))
        setAccessibilityValue(done ? 1 : 0)
    }

    @objc private func pressed() {
        if let press { return press() }
        editor?.tickTitle()
        dress()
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
    private var timer: Timer?
    private let overlay = PictureOverlay()
    private var wiggle: Frames?
    /// Videos that were started, by block; the rest show a still.
    private var players: [String: NotePlayer] = [:]
    private var tables: [String: TableView] = [:]
    var onMoveUpPastStart: ((_ x: CGFloat) -> Void)?
    /// ⌫ at the head of the text: the first line goes to the row above.
    var onMergeUp: ((_ words: String, _ rest: [PageItem]?) -> Void)?
    var onEscape: (() -> Void)?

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

    private func redrawPictures() {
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
                let x = textContainerOrigin.x + CGFloat(marker.indent) * PageLists.indentStep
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
                    style.headIndent = CGFloat(marker.indent) * PageLists.indentStep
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
                style.defaultTabInterval = PageLists.indentStep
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
                    let indent = CGFloat(sign.at - start) * PageLists.indentStep
                    // A box and its space are a step wide by themselves.
                    let isBox = textStorage.attribute(.attachment, at: sign.at, effectiveRange: nil) != nil
                    let width = isBox
                        ? PageLists.indentStep
                        : (text.substring(with: NSRange(location: sign.at, length: sign.length)) as NSString)
                            .size(withAttributes: font).width
                    style.firstLineHeadIndent = sign.inset
                    style.tabStops = (1...8).map {
                        NSTextTab(textAlignment: .left, location: CGFloat($0) * PageLists.indentStep + sign.inset)
                    }
                    let room = PageLists.indentStep - sign.inset - width
                    style.headIndent = indent + max(PageLists.indentStep, sign.inset + width + min(0, room))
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

    override func insertText(_ string: Any, replacementRange: NSRange) {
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
        for link in textStorage.map(PageLinks.chips) ?? [] {
            PageLinks.fill(in: window, hovered: link.range == hoveredLink).setFill()
            for plate in PageLinks.plates(self, link.range) {
                NSBezierPath.smooth(plate, radius: plate.height / 2).fill()
            }
        }
        SoftSelection.fill(SoftSelection.rects(self, selectedRange()), SoftSelection.ink(in: window))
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
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        SoftSelection.hush(self)
        needsDisplay = true
        typingAttributes = Self.textAttributes
        redrawPictures()
        if slash != nil, !stillSelecting { DispatchQueue.main.async { [weak self] in self?.followSlash() } }
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func moveDown(_ sender: Any?) {
        let x = caretWindowX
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

    fileprivate func play(_ picture: PictureAttachment) {
        guard players[picture.blockId] == nil else { return }
        let view = NotePlayer()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: URL(fileURLWithPath: picture.path))
        view.wantsLayer = true
        view.layer?.cornerRadius = Layout.imageRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        players[picture.blockId] = view
        addSubview(view)
        redrawPictures()
        view.player?.play()
    }

    private func placePlayers() {
        overlay.playing = Set(players.keys)
        guard !players.isEmpty else { return }
        let frames = pictureFrames()
        for (block, view) in players {
            if let found = frames.first(where: { $0.1.blockId == block }) {
                view.frame = found.2
            } else {
                view.player?.pause()
                view.removeFromSuperview()
                players[block] = nil
                overlay.playing.remove(block)
            }
        }
    }

    private func pauseVideos() {
        players.values.forEach { $0.player?.pause() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window
            )
        } else {
            pauseVideos()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        pauseVideos()
    }

    @objc private func windowClosing() { pauseVideos() }

    // MARK: - Quick Look

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.attach(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.detach(panel)
    }

    override func mouseDown(with event: NSEvent) {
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
            let words = PageLinks.plain(textStorage.attributedSubstring(from: first)).string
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

    private func showHandle() {
        let target = pulling ?? hovered
        if let target { handled = target }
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

    /// The system's glass button over each video that stands still.
    private var buttons: [String: (button: NSButton, picture: PictureAttachment)] = [:]

    func placeButtons(_ videos: [(PictureAttachment, NSRect)]) {
        for (block, entry) in buttons where !videos.contains(where: { $0.0.blockId == block }) {
            entry.button.removeFromSuperview()
            buttons[block] = nil
        }
        for (picture, rect) in videos {
            let button = buttons[picture.blockId]?.button ?? {
                let button = NSButton(
                    image: TaskImages.playGlyph(),
                    target: self, action: #selector(playPressed)
                )
                button.bezelStyle = .glass
                button.borderShape = .circle
                button.controlSize = .regular
                // The system's own dark glass under a white sign, in either theme.
                button.appearance = NSAppearance(named: .darkAqua)
                button.contentTintColor = .white
                button.wantsLayer = true
                button.shadow = TaskImages.playShadow()
                addSubview(button)
                return button
            }()
            buttons[picture.blockId] = (button, picture)
            let side = Layout.playButtonSide
            // Whole points: a button between pixels shakes as the picture resizes.
            button.frame = NSRect(
                x: (rect.midX - side / 2).rounded(), y: (rect.midY - side / 2).rounded(), width: side, height: side
            )
        }
    }

    @objc private func playPressed(_ sender: NSButton) {
        guard let picture = buttons.values.first(where: { $0.button === sender })?.picture else { return }
        owner?.play(picture)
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
            if selected {
                let ring = TaskImages.continuous(rect.insetBy(dx: 1.5, dy: 1.5), Layout.imageRadius - 1.5)
                ring.lineWidth = 3
                Palette.accent.setStroke()
                ring.stroke()
            }
            if attachment.blockId == handled, handleAlpha > 0 {
                ResizeHandle.draw(in: rect, alpha: handleAlpha)
            }
            context.restoreGState()
        }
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
private final class NotePlayer: AVPlayerView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        ResizeHandle.zone(frame).contains(point) ? nil : super.hitTest(point)
    }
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

    private var textHeight: CGFloat {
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

    @objc private func editorResized() {
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        editor.updateSize(width: bounds.width, viewportHeight: 1)
        invalidateIntrinsicContentSize()
    }

    func reload() {
        editor.apply(rows: editor.fetchRows())
        needsLayout = true
    }
}

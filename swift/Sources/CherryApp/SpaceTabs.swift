import AppKit
import CoreGraphics
import SwiftUI
import YattFFIBindings
import CherryUI

/// A space's running timer, as its plate shows it.
enum PlateTimer: Equatable {
    case stopwatch
    /// The part of the phase that has passed.
    case pomodoro(Double)

    init?(_ state: TimerState) {
        guard state.isRunning || state.elapsedMs > 0 && state.phase != .idle else { return nil }
        if state.mode == .stopwatch {
            self = .stopwatch
        } else {
            guard state.phase != .idle, let left = state.remainingMs,
                  let all = state.plannedMs, all > 0 else { return nil }
            self = .pomodoro(1 - Double(left) / Double(all))
        }
    }
}

/// The spaces beside the traffic lights, as tabs: the board's little plate and
/// its name (owner 2026-12-13, the reference: Rex). A capsule of Liquid Glass
/// slides under the open one; a tab under the mouse shows «⋯», its name
/// melting away beneath.
final class SpaceTabs: NSView {
    var onSelect: ((String) -> Void)?
    var onAdd: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onDelete: ((String) -> Void)?
    /// A space began to go, was taken back, or went.
    var onDoom: (() -> Void)?
    var onColor: ((String, UInt8) -> Void)?
    var onMove: ((String, Int) -> Void)?
    /// The row's width or the open tab changed: the scroller follows.
    var onPlaced: ((NSRect?) -> Void)?
    private var lifted: String?

    private let plate = TabPlate()
    /// The names beside the glass; the ones under it are drawn by the glass,
    /// which would blur anything laid over it.
    private let strip = StripView()

    /// The melt's other half: the glass takes no mask, so the ground is
    /// laid back over it, under the names, by the mask's own gradient.
    private let glassMelt = MeltView()

    /// The strip's layer: the melt mask sits on it.
    var stripLayer: CALayer? { strip.layer }
    /// The glass's own layer: it takes no melt mask (a masked ancestor
    /// breaks Liquid Glass — the backdrop stops rendering properly).
    var glassLayer: CALayer? { plate.layer }
    private var tabs: [(id: String, button: TabButton, face: TabFace)] = []

    // MARK: Down the sidebar

    /// The same strip laid down a list (owner 2026-12-24: «один в один»):
    /// everything below is written along the strip, not along x.
    let vertical: Bool
    /// The header's strip, where a space's timer, deletion, agent and menu
    /// live; the list's faces only mirror them. `nil` in the header.
    private weak var primary: SpaceTabs?
    /// The list's own rows round the spaces.
    static let archiveRow = "cherry.archive"
    static let addRow = "cherry.add"
    /// The archive stands apart: a breath and the «Spaces» line under it.
    private static let section: CGFloat = 12 + SidebarTitle.height
    private var title: SidebarTitle?

    /// Which of the strip's places a hand may carry: the spaces'.
    private var carriable: Range<Int> { vertical ? 1..<max(1, tabs.count - 1) : 0..<tabs.count }

    private func along(_ point: NSPoint) -> CGFloat { vertical ? point.y : point.x }
    private func start(_ rect: NSRect) -> CGFloat { vertical ? rect.minY : rect.minX }
    private func end(_ rect: NSRect) -> CGFloat { vertical ? rect.maxY : rect.maxX }
    private func length(_ index: Int) -> CGFloat { vertical ? Self.height : tabs[index].face.width }
    private func rect(at: CGFloat, length: CGFloat) -> NSRect {
        vertical
            ? NSRect(x: 0, y: at, width: bounds.width, height: length)
            : NSRect(x: at, y: 0, width: length, height: Self.height)
    }

    /// Where every one stands, in the order given.
    private func spots(_ order: [Int]? = nil) -> [NSRect] {
        var at: CGFloat = vertical ? SidebarPreference.gap / 2 : 0
        return (order ?? Array(tabs.indices)).enumerated().map { slot, index in
            if vertical, slot == 1 { at += Self.section }
            defer { at += length(index) + Self.gap }
            return rect(at: at, length: length(index))
        }
    }

    private func isDooming(_ id: String) -> Bool { (primary ?? self).isDoomed(id) }
    /// Each space's own colour, by id: the drop ring takes it from here.
    private var colors: [String: UInt8] = [:]
    private var dropdown: GlassMenu?
    /// The space the standing dropdown belongs to, for the plate's removal.
    private var dropdownSpace: String?
    private var current = ""
    private var hovered: Int?
    /// The row's one «+»: it rides at the row's very end and scrolls with
    /// the whole bar — the whole toolbar is a scroll container, nothing
    /// sticks (owner 2026-12-16).
    private let addButton = PlusButton()

    /// The «+» takes clicks only while it shows: at rest it is cleared, and
    /// a tab may lie under its sticky place.
    private final class PlusButton: NSButton {
        override func hitTest(_ point: NSPoint) -> NSView? {
            alphaValue < 0.05 ? nil : super.hitTest(point)
        }
    }

    /// Rex's row (measured 2026-12-13).
    static let height: CGFloat = 30
    /// The time to take a deletion back.
    static let grace: TimeInterval = 5
    /// Spaces on their way out, and when they go.
    private var doomed: [String: (timer: Timer, end: Date)] = [:]
    /// A space just made, waiting for its place to pop into.
    private var born: String?
    private static let gap: CGFloat = 2

    init(vertical: Bool = false, mirroring primary: SpaceTabs? = nil) {
        self.vertical = vertical
        self.primary = primary
        super.init(frame: .zero)
        // The glass stands beside the strip, never inside a layer the melt
        // masks: an ancestor mask breaks its Liquid Glass backdrop.
        addSubview(plate)
        plate.wantsLayer = true
        strip.wantsLayer = true
        addSubview(glassMelt)
        strip.glass = plate
        addSubview(strip)
        // The «+» stands above the strip, past the melt's mask: it sticks
        // at the right edge and never melts (owner 2026-12-16).
        addSubview(addButton)
        // A layer of its own keeps it over the melt's.
        addButton.wantsLayer = true
        // Same as the dots button: the default "Button" would come out if
        // the image ever stops drawing.
        addButton.title = ""
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L10n.Space.new)
        addButton.isBordered = false
        addButton.contentTintColor = Palette.iconRest
        addButton.toolTip = L10n.Space.new
        addButton.target = self
        addButton.action = #selector(add)
        addButton.alphaValue = 0
        // The list writes «New space» as a row of its own.
        addButton.isHidden = vertical
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        vertical
            ? NSSize(width: NSView.noIntrinsicMetric, height: (spots().last?.maxY ?? 0) + SidebarPreference.gap / 2)
            : NSSize(width: fullWidth, height: Self.height)
    }

    /// The row's own width, the «+» counted in: there is one «+», and it
    /// belongs to the row (owner 2026-12-15).
    var fullWidth: CGFloat { tabs.reduce(0) { $0 + $1.face.width + Self.gap } + Self.height }

    /// The scroller rides any strip that gives it these (owner 2026-12-17).
    var rowHeight: CGFloat { Self.height }
    var tailButtonWidth: CGFloat { vertical ? 0 : Self.height }

    /// Where the «+» would stand at the row's end.
    var addNaturalX: CGFloat {
        vertical ? intrinsicContentSize.height : tabs.reduce(0) { $0 + $1.face.width + Self.gap }
    }

    /// Where the «+» stands now: for the scroller's tests.
    var plusX: CGFloat { addButton.frame.minX }
    /// The glass pill's middle in the row's own coordinates; tests read it
    /// to sample the melt over the glass.
    var pillX: CGFloat { plate.frame.midX }
    /// The room's edge the «+» sticks at, in the row's coordinates; nil
    /// lets it ride free at the row's end.
    private var addLimit: CGFloat?

    /// The scroller tells the row where its melted edge is: the «+» stops
    /// there instead of running past it (owner 2026-12-15).
    func stickAdd(at limit: CGFloat?) {
        addLimit = limit
        // No natural clamp: while the hand pulls past the end the raw limit
        // goes beyond the row's end, and the «+» must keep standing at the
        // melted edge, not ride away with the row (owner 2026-12-16).
        addButton.frame.origin.x = limit ?? addNaturalX
    }

    /// A tab carried by hand.
    var isCarrying: Bool { lifted != nil }
    /// The tabs' spaces, left to right.
    var spaceIds: [String] { tabs.map(\.id) }

    private var shown: [SpaceInfo] = []
    private var clock: (space: String, look: PlateTimer)?

    /// What runs in a space, shown on its plate.
    func timer(_ look: PlateTimer?, on space: String?) {
        clock = look.flatMap { look in space.map { (space: $0, look: look) } }
        for id in tabs.map(\.id) {
            faces(of: id).forEach { $0.timer(id == clock?.space ? clock?.look : nil) }
        }
    }

    // MARK: Faces standing elsewhere

    /// The sidebar's rows wear the tabs' own face, so whatever happens to a
    /// space on its tab happens on its row (owner 2026-12-22).
    private var mirrored: [(id: String, face: Mirror)] = []
    private struct Mirror { weak var face: TabFace? }
    /// The rows' own answer for a task carried over them.
    var rowAt: ((NSPoint) -> (id: String, frame: NSRect)?)?
    var rowMark: ((String?) -> Void)?

    func mirror(_ face: TabFace, of id: String) {
        mirrored.removeAll { $0.face.face == nil }
        mirrored.append((id, Mirror(face: face)))
        face.timer(id == clock?.space ? clock?.look : nil)
        if let index = tabs.firstIndex(where: { $0.id == id }) { face.plateNumber(numbered ? index + 1 : nil) }
        if thinking[id] != nil { face.think(true) }
        face.menuOpen = dropdownSpace == id && dropdown?.isOpen == true
        if let doom = doomed[id] { face.doom(for: max(0, doom.end.timeIntervalSinceNow), of: Self.grace) }
    }

    /// The name as the tab says it: another space's carries the running time.
    func title(of space: SpaceInfo) -> String {
        guard note?.space == space.id, space.id != current else { return space.name }
        // A nameless space shows the note alone, no leading «·».
        let text = note?.text ?? ""
        return space.name.isEmpty ? text : "\(space.name) · \(text)"
    }
    private var note: (text: String, space: String)?

    /// The running time beside another space's name.
    func note(_ text: String?, on space: String?) {
        let new = text.flatMap { text in space.map { (text: text, space: $0) } }
        guard new?.text != note?.text || new?.space != note?.space else { return }
        note = new
        show(shown, current: current)
        for space in shown {
            let title = title(of: space)
            for one in mirrored where one.id == space.id { one.face.face?.rename(title) }
        }
    }

    func isDoomed(_ id: String) -> Bool { doomed[id] != nil }

    /// The tab wipes away while its ring runs out; `finish` then deletes.
    func doom(_ id: String, finish: @escaping @MainActor () -> Void) {
        guard doomed[id] == nil else { return }
        let timer = Timer(timeInterval: Self.grace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.settle(id, finish)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        doomed[id] = (timer, Date().addingTimeInterval(Self.grace))
        faces(of: id).forEach { $0.doom(for: Self.grace, of: Self.grace) }
        onDoom?()
    }

    /// The count is over: the ring becomes a ticked box and goes, then the space.
    private func settle(_ id: String, _ finish: @escaping @MainActor () -> Void) {
        let quick = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !quick { faces(of: id).forEach { $0.tickOff() } }
        let timer = Timer(timeInterval: quick ? 0.05 : 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.doomed[id] = nil
                finish()
                self?.onDoom?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        doomed[id] = (timer, Date())
    }

    func revive(_ id: String) {
        guard let doom = doomed.removeValue(forKey: id) else { return }
        doom.timer.invalidate()
        faces(of: id).forEach { $0.revive() }
        onDoom?()
    }

    static let agentAt = Notification.Name("cherry.agentAt")
    /// A call came back wrong: the tab's dots wiggle.
    static let agentFailedAt = Notification.Name("cherry.agentFailedAt")
    private var thinking: [String: Timer] = [:]

    /// An agent's call came back wrong: the space's dots wiggle once.
    @objc private func agentFailed(_ note: Notification) {
        guard let id = note.object as? String, window != nil else { return }
        faces(of: id).forEach { $0.agentError() }
    }

    /// An agent touched a space: its tab thinks until the calls stop.
    @objc private func agent(_ note: Notification) {
        guard let id = note.object as? String, window != nil else { return }
        if thinking[id] == nil {
            faces(of: id).forEach { $0.think(true) }
            // The menu standing on this space pours the plate in at once
            // (owner 2026-12-18).
            if dropdownSpace == id, let menu = dropdown,
               let content = menu.content as? TabMenu {
                content.agentStarted()
            }
        }
        thinking[id]?.invalidate()
        let timer = Timer(timeInterval: 8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thinking[id] = nil
                self?.faces(of: id).forEach { $0.think(false) }
                // The menu standing on this space loses its info plate at
                // once (owner 2026-12-18).
                if self?.dropdownSpace == id, let menu = self?.dropdown,
                   let content = menu.content as? TabMenu {
                    content.agentStopped()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        thinking[id] = timer
    }

    private func faces(of id: String) -> [TabFace] {
        (tabs.first { $0.id == id }.map { [$0.face] } ?? [])
            + mirrored.filter { $0.id == id }.compactMap(\.face.face)
    }

    func show(_ spaces: [SpaceInfo], current: String) {
        // Opening a space by any road takes its deletion back.
        if current != self.current { revive(current) }
        shown = spaces
        let moved = current != self.current && !self.current.isEmpty
        self.current = current
        // The views live as long as the spaces do, so a switch only changes
        // them and nothing blinks.
        var was: [String: CGFloat] = [:]
        var plateWas: CGFloat?, addWas: CGFloat?
        let ids = vertical ? [Self.archiveRow] + spaces.map(\.id) + [Self.addRow] : spaces.map(\.id)
        if tabs.map(\.id) != ids {
            if window != nil, tabs.contains(where: { tab in !ids.contains(tab.id) }) {
                for tab in tabs { was[tab.id] = start(tab.button.frame) }
                plateWas = start(plate.frame)
                addWas = start(addButton.frame)
            }
            let known = Set(tabs.map(\.id))
            born = known.isEmpty ? nil : spaces.map(\.id).first { !known.contains($0) }
            rebuild(ids)
        }
        if vertical {
            for tab in tabs where tab.id == Self.archiveRow || tab.id == Self.addRow {
                tab.face.inked(tab.id == current)
                tab.button.isCurrent = tab.id == current
                tab.button.setAccessibilityLabel(tab.id == Self.addRow ? L10n.Space.new : L10n.Sidebar.archive)
            }
        }
        for (index, space) in spaces.enumerated() {
            let tab = tabs[vertical ? index + 1 : index]
            tab.face.show((primary ?? self).title(of: space), space.id == current ? Palette.textPrimary : Palette.textSecondary)
            tab.button.setAccessibilityLabel(space.name)
            tab.face.tintPlate(space.color)
            colors[space.id] = space.color
            tab.face.plateIcon(SpaceIcons.of(space.id))
            tab.button.isCurrent = space.id == current
        }
        paint()
        invalidateIntrinsicContentSize()
        needsLayout = true
        place(animated: moved)
        if let plateWas, let addWas { close(from: was, plate: plateWas, add: addWas) }
    }

    /// The tabs after one that is gone slide into its room.
    private func close(from was: [String: CGFloat], plate plateWas: CGFloat, add addWas: CGFloat) {
        layoutSubtreeIfNeeded()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
        var moves: [(NSView, CGFloat)] = tabs.compactMap { tab in
            was[tab.id].map { (tab.button, $0 - start(tab.button.frame)) }
        }
        moves.append((addButton, addWas - start(addButton.frame)))
        if !(vertical ? Glide.isMovingY(plate) : Glide.isMoving(plate)) { moves.append((plate, plateWas - start(plate.frame))) }
        for (view, travel) in moves where abs(travel) > 0.5 {
            view.wantsLayer = true
            let law = Motion.normal.eased
            let slide = CASpringAnimation(keyPath: vertical ? "transform.translation.y" : "transform.translation.x")
            slide.fromValue = travel
            slide.toValue = 0
            slide.mass = law.mass
            slide.stiffness = law.stiffness
            slide.damping = law.damping
            slide.duration = slide.settlingDuration
            view.layer?.add(slide, forKey: "close")
        }
    }

    private func rebuild(_ ids: [String]) {
        dropdown?.close()
        pressed = false
        colors = [:]
        tabs.forEach { $0.button.removeFromSuperview() }
        hovered = nil
        tabs = ids.enumerated().map { index, id in
            let button = TabButton(title: "", target: self, action: #selector(select(_:)))
            button.isBordered = false
            button.tag = index
            if !vertical, index < 9 { button.toolTip = "⌘\(index + 1)" }
            button.onRightClick = { [weak self] in self?.popUp(id) }
            button.onPress = { [weak self] event in self?.press(id, event) }
            button.onDrag = { [weak self] event in self?.drag(event) }
            button.onRelease = { [weak self] in self?.release() ?? false }
            let face = switch id {
            case Self.archiveRow: TabFace(symbol: "archivebox", name: L10n.Sidebar.archive)
            case Self.addRow: TabFace(symbol: "plus", name: L10n.Space.new)
            default: TabFace()
            }
            face.onMore = { [weak self] in self?.popUp(id) }
            button.addSubview(face)
            strip.addSubview(button)
            return (id, button, face)
        }
        if vertical {
            if title == nil {
                let line = SidebarTitle(L10n.Sidebar.spaces)
                strip.addSubview(line)
                title = line
            }
            for tab in tabs where tab.id != Self.archiveRow && tab.id != Self.addRow {
                primary?.mirror(tab.face, of: tab.id)
            }
        }
        // The glass lies over the open tab: its press is that tab's.
        plate.onPress = { [weak self] event in
            guard let self else { return }
            press(current, event)
        }
        plate.onDrag = { [weak self] event in self?.drag(event) }
        plate.onRelease = { [weak self] event in
            guard let self, !release(),
                  let face = tabs.first(where: { $0.id == self.current })?.face,
                  face.isOnDots(event.locationInWindow) else { return }
            popUp(current)
        }
        plate.onRightClick = { [weak self] in
            guard let self else { return }
            popUp(current)
        }
        if !vertical {
            timer(clock?.look, on: clock?.space)
            applyNumbers()
        }
        for (id, doom) in doomed {
            faces(of: id).forEach { $0.doom(for: max(0, doom.end.timeIntervalSinceNow), of: Self.grace) }
        }
    }

    /// Another space's tab under the point, with its frame in the window.
    /// Any tab under this point of the window, the open one too.
    func hasTab(at point: NSPoint) -> Bool {
        !isHiddenOrHasHiddenAncestor && tabs.contains { $0.button.frame.contains(convert(point, from: nil)) }
    }

    func tab(at point: NSPoint) -> (id: String, frame: NSRect)? {
        if let row = rowAt?(point), row.id != current { return row }
        // With the sidebar out the header's tabs are not there to be hit.
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: nil)
        guard visibleRect.contains(local),
              let tab = tabs.first(where: { $0.id != current && $0.button.frame.contains(local)
                  && $0.id != Self.archiveRow && $0.id != Self.addRow && !isDooming($0.id) })
        else { return nil }
        return (tab.id, convert(tab.button.frame, to: nil))
    }

    /// Marks the tab a dragged task would be dropped on: a ring in the
    /// hovered space's own colour (owner 2026-12-17).
    func highlight(_ id: String?) {
        rowMark?(id)
        for tab in tabs {
            tab.button.ring.color = ringColor(for: tab.id)
            tab.button.ring.show(tab.id == id)
        }
    }

    /// While «Акцент в цвет спейса» is on, the ring takes the hovered
    /// space's own colour; off, the ring like everything else takes the
    /// settings accent (owner 2026-12-17).
    func ringColor(for id: String) -> NSColor {
        SpaceAccent.isOn ? SpacePalette.tint(colors[id] ?? 0) : Palette.accent
    }

    override func layout() {
        super.layout()
        strip.frame = bounds
        // A tick of the clock must not snap a held tab home.
        if lifted != nil { return }
        // The signs stand under the red light's middle (owner 2026-12-22).
        let sign = vertical
            ? (SidebarPreference.signAt(in: self).map { $0 - SidebarPreference.plateInset } ?? SidebarPreference.signRest - SidebarPreference.plateInset)
            : nil
        for (tab, frame) in zip(tabs, spots()) {
            tab.button.frame = frame
            tab.face.rowSign = sign
            // The open tab's face is pinned by the glass, not by the button.
            if tab.face !== plate.hosted { tab.face.frame = tab.button.bounds }
        }
        // Out past the strip's edge, as the cells stood: the line finds the signs itself.
        title?.frame = NSRect(
            x: -SidebarPreference.plateInset, y: SidebarPreference.gap / 2 + Self.height + Self.gap + 12 - 1,
            width: bounds.width + 2 * SidebarPreference.plateInset, height: SidebarTitle.height
        )
        // The «+» sticks at the melted edge; nil is not told here — the
        // scroller's stick() runs on every scroll and resize (owner
        // 2026-12-15).
        if !vertical {
            addButton.frame = NSRect(x: addLimit ?? addNaturalX, y: 0, width: Self.height, height: Self.height)
        }
        place(animated: false)
        watchBand()
        pop()
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { hover(event) }

    override func mouseMoved(with event: NSEvent) { hover(event) }

    override func mouseExited(with event: NSEvent) {
        addButton.contentTintColor = Palette.iconRest
        setHovered(nil)
    }

    // MARK: - The header band

    /// «+» shows while the mouse is anywhere along the window's header
    /// (owner 2026-12-13), so the area is watched on the window's own frame.
    private let band = BandWatch()
    private var bandArea: (view: NSView, area: NSTrackingArea)?

    override func viewDidMoveToWindow() {
        NotificationCenter.default.removeObserver(self, name: Self.agentAt, object: nil)
        NotificationCenter.default.removeObserver(self, name: Self.agentFailedAt, object: nil)
        // The list hears all of it through the header's faces.
        if vertical {
            super.viewDidMoveToWindow()
            watchClicks()
            return
        }
        if window != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(agent(_:)), name: Self.agentAt, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(agentFailed(_:)), name: Self.agentFailedAt, object: nil)
        }
        super.viewDidMoveToWindow()
        watchClicks()
        watchCommand()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(watchBand),
                name: NSWindow.didResizeNotification, object: window
            )
        }
        watchBand()
    }

    @objc private func watchBand() {
        guard !vertical else { return }
        if let bandArea { bandArea.view.removeTrackingArea(bandArea.area) }
        bandArea = nil
        guard let root = window?.contentView?.superview ?? window?.contentView else { return }
        let own = convert(bounds, to: root)
        // As far above the tabs as below them: the whole toolbar's height.
        let top = root.isFlipped ? own.minY : root.bounds.maxY - own.maxY
        let height = own.height + 2 * max(0, top)
        let rect = NSRect(
            x: 0, y: root.isFlipped ? 0 : root.bounds.maxY - height,
            width: root.bounds.width, height: height
        )
        band.changed = { [weak self] inside in
            guard let self else { return }
            // As the column's «+» does: quick to come, softer to go.
            if inside {
                Glide.alpha(addButton, to: 1, law: Motion.faster.eased)
            } else {
                Glide.alpha(addButton, to: 0)
            }
        }
        let area = NSTrackingArea(
            rect: rect, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: band
        )
        root.addTrackingArea(area)
        bandArea = (root, area)
    }

    /// A tab pulled along the row; the others make way on the spring the
    /// ticked tasks move by. A pulled tab opens first, so the glass comes with
    /// it. Real mouse events, not a loop of our own: the springs stood still
    /// while such a loop ran.
    private struct Pull {
        let id: String
        let start: CGFloat
        let home: CGFloat
        var to: Int
        var moving = false
    }

    private var pull: Pull?
    /// A hand is down on the strip, carrying or not.
    private var pressed = false
    /// When the carried one has come to rest.
    private var landed = Date.distantPast
    private var clicks: Any?

    /// While ⌘ is down the badges read their places instead of icons
    /// (owner 2026-12-18) — the ⌘1…⌘9 cheat sheet. The numbers stand only
    /// while ⌘ is down alone and nothing has been done since it went down:
    /// any key or click cancels them until ⌘ is pressed afresh.
    private var numbered = false {
        didSet { applyNumbers() }
    }

    private var commandWatch: Any?
    private var commandDown = false
    private var commandClean = false

    private func watchCommand() {
        commandWatch.map(NSEvent.removeMonitor)
        commandWatch = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard window != nil else { return }
        commandWatch = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .scrollWheel,
                       .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let type = event.type
            let command = event.modifierFlags.contains(.command)
            // Only ⌘ by itself, caps lock aside, counts as "holding".
            let alone = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.command, .capsLock]).isEmpty
            MainActor.assumeIsolated {
                self?.readCommand(type: type, command: command, alone: alone)
            }
            return event
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(commandOff),
            name: NSWindow.didResignKeyNotification, object: window
        )
        commandDown = NSEvent.modifierFlags.contains(.command)
        commandClean = false
        numbered = false
    }

    private func readCommand(type: NSEvent.EventType, command: Bool, alone: Bool) {
        if type == .flagsChanged {
            if command && !commandDown { commandClean = true } // a fresh press
            if commandDown && !alone { commandClean = false } // another key joined
            if !command { commandClean = false }
            commandDown = command
            numbered = command && commandClean && alone
        } else if commandDown {
            // A key typed or a click made: the cheat sheet is over.
            commandClean = false
            numbered = false
        }
    }

    @objc private func commandOff() {
        commandDown = false
        commandClean = false
        numbered = false
    }

    private func applyNumbers() {
        for (index, tab) in tabs.enumerated() {
            faces(of: tab.id).forEach { $0.plateNumber(numbered ? index + 1 : nil) }
        }
    }

    private func watchClicks() {
        clicks.map(NSEvent.removeMonitor)
        clicks = nil
        guard window != nil else { return }
        // A second button while carrying sets the tab down where it is.
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self, pull?.moving == true else { return event }
            _ = release()
            return nil
        }
    }


    private func press(_ id: String, _ event: NSEvent) {
        guard !isDooming(id), let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        // Its own place, wherever it happens to be flying just now.
        pull = carriable.contains(from) ? Pull(
            id: id, start: along(convert(event.locationInWindow, from: nil)),
            home: start(spots()[from]) - start(spots()[carriable.lowerBound]), to: from - carriable.lowerBound
        ) : nil
        // Whatever was waiting to tidy up waits for this hand to let go.
        pressed = true
        homeward?.cancel()
        // The glass swells under the hand, and what the open tab says swells
        // with it: its face goes inside. Another press keeps it there, so a
        // run of them does not flash the name to and fro (owner 2026-12-24).
        if id == current {
            touched = id
            setOpenFaceInGlass(true)
        }
    }

    private func drag(_ event: NSEvent) {
        guard var now = pull, carriable.count > 1,
              let from = tabs.firstIndex(where: { $0.id == now.id }) else { return }
        let travel = along(convert(event.locationInWindow, from: nil)) - now.start
        if !now.moving {
            guard abs(travel) > TabCarry.slop else { return }
            now.moving = true
            pull = now
            lifted = now.id
            addSubview(plate, positioned: .below, relativeTo: glassMelt)
            dropdown?.close()
            setHovered(nil)
            // Carrying a tab does not open it. The glass stays on the open
            // one; carried, it rides over the strip, so the open face goes
            // inside it.
            strip.addSubview(tabs[from].button)
            plateOver = now.id == current
            if now.id == current { setOpenFaceInGlass(true) }
            // What is carried goes over the rest.
            drawVeil(now.id)
            if now.id == current { addSubview(plate, positioned: .above, relativeTo: strip) }
        }
        let button = tabs[from].button
        let size = length(from)
        let first = start(spots()[carriable.lowerBound])
        let total = carriable.reduce(0) { $0 + length($1) + Self.gap }
        let at = first + TabCarry.position(home: now.home, travel: travel, total: total - Self.gap, length: size)
        // Under the hand there is no spring: tab and glass stay on it.
        hold(button, at: at, length: size)
        if now.id == current { hold(plate, at: at, length: size) }
        let others = carriable.filter { $0 != from }.map { length($0) }
        let place = TabCarry.place(at: at - first, length: size, others: others, gap: Self.gap)
        if place != now.to {
            now.to = place
            // A light tap as the carried one passes a place (owner 2026-12-24).
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            settle(from: from, to: carriable.lowerBound + place, held: true)
        }
        pull = now
        button.autoscroll(with: event)
    }

    private func hold(_ view: NSView, at: CGFloat, length: CGFloat) {
        guard vertical else { return Glide.hold(view, x: at, width: length) }
        Glide.stop(view, "y")
        view.frame = NSRect(x: view.frame.minX, y: at, width: view.frame.width, height: length)
    }

    private func span(_ view: NSView, to frame: NSRect, spring: Spring) {
        guard vertical else { return Glide.span(view, x: frame.minX, width: frame.width, spring: spring) }
        view.setFrameSize(frame.size)
        Glide.value(view, "y", from: view.frame.minY, to: frame.minY, law: PointSpring(spring: spring)) {
            [weak view] in view?.setFrameOrigin(NSPoint(x: frame.minX, y: $0))
        }
    }

    /// True when the press had turned into a drag.
    private func release() -> Bool {
        pressed = false
        guard let now = pull else {
            // A row that is not carried: its face only went in for the press.
            goHome()
            return false
        }
        pull = nil
        guard now.moving, let from = tabs.firstIndex(where: { $0.id == now.id }) else {
            goHome()
            return false
        }
        let to = carriable.lowerBound + now.to
        let moved = to != from
        settle(from: from, to: to, held: false)
        // The views keep their places in the new order, nothing is rebuilt.
        tabs.insert(tabs.remove(at: from), at: to)
        for (index, tab) in tabs.enumerated() {
            tab.button.tag = index
            if !vertical { tab.button.toolTip = index < 9 ? "⌘\(index + 1)" : nil }
        }
        if !vertical { applyNumbers() }
        // The face's place moves with the new order; it rides its glass
        // until both have landed.
        plate.place(spots())
        plate.held = tabs.firstIndex { $0.id == current }
        // Kept at once: a carry begun before the landing must find this order.
        if moved { onMove?(now.id, now.to) }
        landed = Date().addingTimeInterval(TabCarry.landing)
        goHome()
        return true
    }

    // MARK: - The names under a carried tab

    private var veiled: String?
    private var veil: CGFloat = 0
    private var veilTimer: Timer?
    private static let melt: CGFloat = 14

    private func drawVeil(_ id: String) {
        veiled = id
        guard veilTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepVeil() }
        }
        RunLoop.main.add(timer, forMode: .common)
        veilTimer = timer
    }

    /// The other names fade out towards what is carried, by their own mask,
    /// which follows it every frame and comes and goes softly. When the
    /// glass itself is carried (the open tab), no veil: the text behind the
    /// glass must stay seen (owner 2026-12-16).
    private func stepVeil() {
        veil += ((lifted == nil || plateOver ? 0 : 1) - veil) * 0.16
        let over = lifted == nil && veil < 0.02
        let carried = tabs.first { $0.id == veiled }?.button.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tab in tabs {
            // The face lives in its button, or in the glass if it is the
            // open one; the mask works wherever it stands.
            let view: NSView = tab.face
            view.wantsLayer = true
            // Only as far as it is truly covered: at rest nothing melts.
            let covered = carried.map {
                let both = $0.intersection(tab.button.frame)
                return vertical ? both.height : both.width
            } ?? 0
            let hold = veil * min(max(covered / Self.melt, 0), 1)
            guard !over, hold > 0.01, tab.id != veiled, let carried, let layer = view.layer else {
                view.layer?.mask = nil
                continue
            }
            let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
            // Over the whole row, not just the visible width: the strip
            // scrolls, and a mask pinned to the first screenful shows its
            // edge on a tab carried to the right (owner 2026-12-17).
            let wide = max(vertical ? strip.bounds.height : strip.bounds.width, spots().last.map(end) ?? 0, 1)
            let at = start(tab.button.frame)
            if vertical {
                // The face counts from its foot, the strip from its head.
                mask.frame = CGRect(x: -8, y: tab.button.frame.height + at - wide, width: tab.button.frame.width + 16, height: wide)
                mask.startPoint = CGPoint(x: 0.5, y: 1)
                mask.endPoint = CGPoint(x: 0.5, y: 0)
            } else {
                mask.frame = CGRect(x: -at, y: -8, width: wide, height: tab.button.frame.height + 16)
                mask.startPoint = CGPoint(x: 0, y: 0.5)
                mask.endPoint = CGPoint(x: 1, y: 0.5)
            }
            func alpha(_ a: CGFloat) -> CGColor { CGColor(gray: 0, alpha: 1 - hold * (1 - a)) }
            // Eased, not straight: no line where the fade begins or ends.
            let steps: [(CGFloat, CGFloat)] = [(1, 1), (0.75, 0.85), (0.5, 0.5), (0.25, 0.15), (0, 0)]
            var colors: [CGColor] = [], places: [NSNumber] = []
            for (far, a) in steps {
                colors.append(alpha(a))
                places.append(NSNumber(value: Double(min(max((start(carried) - far * Self.melt) / wide, 0), 1))))
            }
            for (far, a) in steps.reversed() {
                colors.append(alpha(a))
                places.append(NSNumber(value: Double(min(max((end(carried) + far * Self.melt) / wide, 0), 1))))
            }
            mask.colors = colors
            mask.locations = places
            layer.mask = mask
        }
        CATransaction.commit()
        if over {
            veilTimer?.invalidate()
            veilTimer = nil
            veil = 0
            veiled = nil
        }
    }

    private func settle(from: Int, to: Int, held: Bool) {
        let order = TabCarry.order(tabs.count, from: from, to: to)
        for (index, frame) in zip(order, spots(order)) where index != from || !held {
            let tab = tabs[index]
            // Coming to rest is softer than making way.
            let spring = held ? TabCarry.making : TabCarry.resting
            span(tab.button, to: frame, spring: spring)
            if tab.id == current { span(plate, to: frame, spring: spring) }
        }
    }

    private func hover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        addButton.contentTintColor = addButton.frame.contains(point) ? Palette.iconHover : Palette.iconRest
        setHovered(tabs.firstIndex { $0.button.frame.contains(point) })
    }

    private func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        paint()
    }

    private func paint() {
        for (place, tab) in tabs.enumerated() {
            tab.face.isHovered = place == hovered
            tab.button.showsFill = place == hovered && tab.id != current
        }
    }

    /// The scroller's melt for the glass: `nil` when nothing melts.
    func meltGlass(_ mask: CAGradientLayer?) {
        glassMelt.show(mask, height: bounds.height + 2 * TabScroller.spill)
    }

    /// Where the open tab stands.
    var openFrame: NSRect {
        zip(tabs, spots()).first { $0.0.id == current }?.1 ?? .zero
    }

    private func place(animated: Bool) {
        let spots = spots()
        plate.place(spots)
        setOpenFaceInGlass(plateOver || touched == current)
        guard lifted == nil, let open = tabs.firstIndex(where: { $0.id == current }) else { return }
        let frame = spots[open]
        onPlaced?(animated ? frame : nil)
        let riding = vertical ? Glide.isMovingY(plate) : Glide.isMoving(plate)
        // Under a new space the glass doesn't travel: it pops with the tab.
        if animated, window != nil, current != born {
            span(plate, to: frame, spring: Motion.fast.eased)
        } else if current == born || !riding {
            plate.frame = frame
        } else if vertical {
            plate.setFrameSize(frame.size)
        }
    }

    /// True while the glass rides over the strip: a tab is carried.
    private var plateOver = false

    /// The open tab pressed a moment ago: its face is still in the glass.
    private var touched: String?
    private var homeward: DispatchWorkItem?

    /// The one way out of the glass and out of a carry: once, when no hand
    /// is down, the carried one has landed and the glass has settled. The
    /// next press calls it off, its release asks again (owner 2026-12-24:
    /// a landing's own timer threw the face out from under a held tab).
    private func goHome() {
        homeward?.cancel()
        var wait = max(0, landed.timeIntervalSinceNow)
        if touched != nil { wait = max(wait, Motion.Time.slower) }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !pressed else { return }
            if lifted != nil {
                addSubview(plate, positioned: .below, relativeTo: glassMelt)
                plateOver = false
                lifted = nil
                needsLayout = true
            }
            touched = nil
            setOpenFaceInGlass(false)
        }
        homeward = work
        // Nothing to wait for: at once, before the click picks its tab.
        guard wait > 0 else { return work.perform() }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Only over the strip does the open tab's face live inside the glass —
    /// over the glass the name would blur. At rest it stands in its button
    /// above the glass: true ink, nothing blends it (owner 2026-12-15: the
    /// name must be #000, not the glass's washed one).
    private func setOpenFaceInGlass(_ inside: Bool) {
        guard let open = tabs.firstIndex(where: { $0.id == current }) else { return }
        let want = inside ? tabs[open].face : nil
        guard plate.hosted !== want else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let previous = plate.hosted, let old = tabs.first(where: { $0.face === previous }) {
            previous.removeFromSuperview()
            old.button.addSubview(previous)
            previous.frame = old.button.bounds
        }
        if inside {
            plate.host(want, at: open)
            plate.held = open
        } else {
            plate.host(nil, at: open)
            plate.held = nil
        }
        CATransaction.commit()
    }

    /// A new space slides out from the left, pushing «+» along; no bounce.
    private func pop() {
        guard let id = born, window != nil,
              let tab = tabs.first(where: { $0.id == id }), tab.button.frame.width > 0 else { return }
        born = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
        var moves: [(NSView, CGFloat)] = [(tab.button, -28)]
        if !vertical { moves.append((addButton, -tab.button.frame.width)) }
        if id == current { moves.append((plate, -28)) }
        for (view, travel) in moves {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let law = Motion.normal.eased
            let slide = CASpringAnimation(keyPath: vertical ? "transform.translation.y" : "transform.translation.x")
            slide.fromValue = travel
            slide.toValue = 0
            slide.mass = law.mass
            slide.stiffness = law.stiffness
            slide.damping = law.damping
            slide.duration = slide.settlingDuration
            layer.add(slide, forKey: "born")
            guard view !== addButton else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = Motion.Time.fast
            layer.add(fade, forKey: "bornFade")
        }
    }

    /// The tab's own dropdown, under its dots.
    func showIcon(_ name: String, for id: String) {
        faces(of: id).forEach { $0.plateIcon(name) }
    }

    private func popUp(_ id: String) {
        guard id != Self.archiveRow, id != Self.addRow else { return }
        // The list's row opens the header's own menu, hung on itself.
        if let primary, let tab = tabs.first(where: { $0.id == id }) {
            return primary.openMenu(id, at: tab.button) { [weak self, weak tab = tab.face] color, icon in
                if let color { tab?.tintPlate(color) }
                if let icon { tab?.plateIcon(icon) }
                if color == nil, icon == nil, let self { self.show(self.shown, current: self.current) }
            }
        }
        popUp(id, at: nil, mirror: nil)
    }

    /// The tab's own menu, hung on a place that shows the space elsewhere —
    /// the sidebar's row. `mirror` tells that place what the menu tries on:
    /// a colour, a sign, or, with neither, that a pick has landed.
    func openMenu(_ id: String, at anchor: NSView, mirror: @escaping (UInt8?, String?) -> Void) {
        popUp(id, at: anchor, mirror: mirror)
    }

    private func popUp(_ id: String, at anchor: NSView?, mirror: ((UInt8?, String?) -> Void)?) {
        // Another row's right click moves the menu there; the same one shuts it.
        if dropdown?.isOpen == true, anchor == nil || dropdownSpace == id {
            dropdown?.close()
            dropdownSpace = nil
            return
        }
        guard doomed[id] == nil, let tab = tabs.first(where: { $0.id == id }) else { return }
        var rows = [TabMenu.Row(symbol: "pencil", title: L10n.Common.rename, role: .plain) {
            [weak self] in self?.onRename?(id)
        }]
        if tabs.count - doomed.count > 1 {
            rows.append(TabMenu.Row(symbol: "trash", title: L10n.Common.delete, role: .destructive) {
                [weak self] in self?.onDelete?(id)
            })
        }
        let color = shown.first { $0.id == id }?.color ?? 0
        let content = TabMenu(rows, busy: thinking[id] != nil, color: color, tryColor: { [weak self] tried in
            // Put on for a look; none takes the space's own back.
            guard let self, let own = shown.first(where: { $0.id == id })?.color else { return }
            faces(of: id).forEach { $0.tintPlate(tried ?? own) }
            mirror?(tried ?? own, nil)
        }, pick: { [weak self] number in
            guard let self else { return }
            self.onColor?(id, number)
            // A pick lands: the plate is tossed (owner 2026-12-15).
            self.faces(of: id).forEach { $0.toss() }
            mirror?(nil, nil)
        }, icon: (
            current: SpaceIcons.of(id),
            preview: { [weak self] name in
                self?.faces(of: id).forEach { $0.plateIcon(name) }
                mirror?(nil, name)
            },
            pick: { [weak self] name in
                SpaceIcons.set(name, for: id)
                self?.faces(of: id).forEach { $0.plateIcon(name) }
                mirror?(nil, nil)
            },
            chosen: { [weak self] in
                // An icon pick lands: the plate pops and the sign bounces
                // with it, as the space disc (owner 2026-12-15).
                self?.faces(of: id).forEach { $0.toss(iconBounces: true) }
            }
        )) {
            [weak self] in self?.dropdown?.close()
        }
        let opened = GlassMenu(
            content: content, width: content.frame.width, height: content.frame.height,
            headroom: TabMenu.headroom
        )
        content.onResize = { [weak opened] size in opened?.resize(to: size) }
        opened.onToggle = { [weak self] open in
            guard let self else { return }
            // While the menu stands on its tab, the tab shows no dots.
            self.faces(of: id).forEach { $0.menuOpen = open }
            if !open { self.dropdownSpace = nil }
        }
        let previous = dropdown
        dropdown = opened
        if let anchor {
            opened.toggle(beside: anchor, after: previous)
        } else {
            opened.toggle(anchor: tab.button)
        }
        // After: the menu it took over from says it shut.
        dropdownSpace = id
    }

    @objc private func select(_ sender: NSButton) {
        // A carry lands on its own mouseUp and never reaches here; a click
        // that does reach here must open the tab even while the previous
        // carry is still settling.
        guard tabs.indices.contains(sender.tag) else { return }
        let id = tabs[sender.tag].id
        // A click on a tab on its way out only takes that back.
        if isDooming(id) { return (primary ?? self).revive(id) }
        onSelect?(id)
    }

    @objc private func add() { onAdd?() }
}

extension SpaceTabs: TabStrip {}

/// Owns the header band's tracking area.
private final class BandWatch: NSResponder {
    var changed: ((Bool) -> Void)?

    override func mouseEntered(with event: NSEvent) { changed?(true) }
    override func mouseExited(with event: NSEvent) { changed?(false) }
}

/// A tab's plate, name and «⋯»; under the mouse the name melts into the dots.
final class TabFace: NSView {
    var onMore: (() -> Void)?
    private let badge = BadgeView()
    private let label = NSTextField(labelWithString: "")
    private let more = DotsButton()
    private let fade = CAGradientLayer()

    private static let leading: CGFloat = 8
    /// In a list's row: the sign's middle from the row's left edge; the name
    /// runs to the row's end and the dots sit there. `nil` is a header tab.
    var rowSign: CGFloat? { didSet { if rowSign != oldValue { needsLayout = true } } }
    private var badgeLeft: CGFloat { rowSign.map { $0 - Self.badgeSize.width / 2 } ?? Self.leading }
    private var dotsSide: CGFloat { 22 }
    private var dotsInset: CGFloat { (bounds.height - dotsSide) / 2 }
    private static let height: CGFloat = 30
    private static let badgeSize = NSSize(width: 21, height: 17)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(keyChanged), name: name, object: window)
        }
        tint()
    }

    @objc private func keyChanged() { tint() }

    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            // The face's own hover is the truth: while the menu is up the
            // button never hears its exit, so the fill is dropped here.
            if !isHovered { more.dropFill() }
            // The dots wait out a dwell before standing (owner 2026-12-18,
            // on every tab): the first, quick click is always the tab's
            // own, the menu asks for a pause under the mouse.
            dwell?.cancel()
            dwell = nil
            dotsArmed = false
            if isHovered {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.armDots() }
                }
                dwell = work
                DispatchQueue.main.asyncAfter(deadline: .now() + DotsButton.dwell, execute: work)
            }
            tint()
            stepAside()
            needsLayout = true
        }
    }

    private var dwell: DispatchWorkItem?
    private var dotsArmed = false

    private func armDots() {
        dwell = nil
        guard isHovered, !isDoomed else { return }
        dotsArmed = true
        stepAside()
        needsLayout = true
    }

    /// The menu is standing on this tab: it answers for itself, the dots
    /// keep off (owner 2026-12-18).
    var menuOpen = false

    /// The dots stand while the agent works, or after the hover's dwell.
    private var dotsShown: Bool {
        if symbol != nil { return false }
        if thinkingAgent { return !isDoomed }
        return isHovered && !isDoomed && dotsArmed && !menuOpen
    }

    private var fullWidth: CGFloat { ceil(label.attributedStringValue.size().width) }
    /// A long name stops here and melts away; the whole of it is in «Переименовать».
    private var textWidth: CGFloat { min(fullWidth, roomForText) }
    private var roomForText: CGFloat {
        guard rowSign != nil else { return 150 }
        let start = badgeLeft + Self.badgeSize.width + 2 * Self.labelPad
        return max(0, bounds.width - start - Self.badgePad - Self.tail)
    }
    /// The label's own box: a 4 pt breath before the words and after them,
    /// plus the tail slack — the increase lives in the text, not the plate
    /// (owner 2026-12-18). The plate keeps its plain 8 on both ends.
    private static let labelPad: CGFloat = 4
    private static let tail: CGFloat = 4
    private static let badgePad: CGFloat = 8

    /// The words' box: pad, name, pad, tail.
    private var labelWidth: CGFloat { 2 * Self.labelPad + textWidth + Self.tail }

    var width: CGFloat {
        // A nameless space hugs its badge: no minimum, no spare room
        // (owner 2026-12-18 — the old minWidth 120 is gone).
        if label.stringValue.isEmpty { return Self.leading + Self.badgeSize.width + Self.badgePad }
        return Self.leading + Self.badgeSize.width + labelWidth + Self.badgePad
    }

    /// A row of the list that is no space: a plain sign where the plate stands.
    private var symbol: NSImageView?

    convenience init(symbol name: String, name title: String) {
        self.init()
        let image = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = Palette.textPrimary
        image.imageScaling = .scaleNone
        addSubview(image)
        symbol = image
        badge.isHidden = true
        show(title, Palette.textSecondary)
    }

    init() {
        super.init(frame: .zero)
        addSubview(badge)
        label.font = .systemFont(ofSize: 13)
        label.wantsLayer = true
        addSubview(label)
        more.target = self
        more.action = #selector(showMore)
        more.alphaValue = 0
        addSubview(more)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var rest = Palette.textPrimary

    private var plateColor: UInt8?
    /// A swap is let finish: a change on top of it waits for the last of
    /// them, as the icons do (`SwapIcon`), and the last colour wins
    /// (owner 2026-12-15). The transition then runs from the colour the
    /// pointer left, not from the space's own.
    private static let settle: TimeInterval = 0.28
    private var pendingColor: UInt8?
    private var swapped = Date.distantPast
    private var colorTimer: Timer?

    func timer(_ look: PlateTimer?) { badge.timer = look }

    func plateIcon(_ name: String) { badge.icon = name }

    /// The tab's place while ⌘ is down (owner 2026-12-18).
    func plateNumber(_ n: Int?) { badge.number = n }

    /// The plate pops when a pick lands (owner 2026-12-15); with an icon
    /// pick the sign bounces with it.
    func toss(iconBounces: Bool = false) { badge.bounce(iconBounces: iconBounces) }

    func tintPlate(_ color: UInt8) {
        guard color != pendingColor else { return }
        pendingColor = color
        colorTimer?.invalidate()
        let wait = max(0, Self.settle - Date().timeIntervalSince(swapped))
        guard wait > 0 else { return showPlate() }
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPlate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        colorTimer = timer
    }

    private func showPlate() {
        guard let color = pendingColor else { return }
        pendingColor = nil
        colorTimer = nil
        swapped = Date()
        if plateColor != nil, plateColor != color { badge.wipe() }
        plateColor = color
        badge.tint = SpacePalette.color(color)
    }

    private var isDoomed = false
    private var ring: [CAShapeLayer] = []

    /// The name is wiped off right to left, the plate gives its place to a
    /// ring that runs out; `left` of `total` seconds remain.
    func doom(for left: TimeInterval, of total: TimeInterval) {
        layoutSubtreeIfNeeded()
        isDoomed = true
        wantsLayer = true
        let done = 1 - left / total
        more.alphaValue = 0
        Glide.alpha(badge, to: 0, law: Motion.faster.eased)
        // Around its own middle; `layout` puts it on the plate's place.
        let center = CGPoint.zero
        // From twelve o'clock, clockwise.
        let circle = CGMutablePath()
        circle.addArc(center: center, radius: 5.5, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        ring.forEach { $0.removeFromSuperlayer() }
        ring = [0.18, 1].map { strength in
            let shape = CAShapeLayer()
            shape.path = circle
            shape.fillColor = nil
            shape.lineWidth = 1.75
            shape.lineCap = .round
            effectiveAppearance.performAsCurrentDrawingAppearance {
                shape.strokeColor = Palette.textPrimary.withAlphaComponent(strength).cgColor
            }
            shape.position = CGPoint(x: badgeLeft + Self.badgeSize.width / 2, y: bounds.height / 2)
            layer?.addSublayer(shape)
            return shape
        }
        let drain = CABasicAnimation(keyPath: "strokeEnd")
        drain.fromValue = 1 - done
        drain.toValue = 0
        drain.duration = left
        ring[1].strokeEnd = 0
        ring[1].add(drain, forKey: "drain")

        let wide = textWidth + Self.fadeLength
        let wipe = CAGradientLayer()
        wipe.startPoint = CGPoint(x: 0, y: 0.5)
        wipe.endPoint = CGPoint(x: 1, y: 0.5)
        wipe.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        wipe.locations = [0, NSNumber(value: Double(textWidth / wide)), 1]
        wipe.anchorPoint = .zero
        wipe.bounds = CGRect(x: 0, y: 0, width: wide, height: label.bounds.height)
        wipe.position = CGPoint(x: -wide, y: 0)
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -wide * done
        slide.toValue = -wide
        slide.duration = left
        wipe.add(slide, forKey: "wipe")
        label.layer?.mask = wipe
        evaporate(left: left, done: done)
    }

    private var steam: CAEmitterLayer?

    /// The name leaves as dust from the edge that wipes it.
    private func evaporate(left: TimeInterval, done: Double) {
        steam?.removeFromSuperlayer()
        steam = nil
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let dust = Dust.emitter(
            size: CGSize(width: 2, height: 12), color: label.textColor ?? Palette.textSecondary,
            in: effectiveAppearance
        )
        dust.emitterShape = .rectangle
        dust.emitterCells?.first?.birthRate = 70
        dust.beginTime = CACurrentMediaTime()
        let end = label.frame.minX
        let start = end + textWidth * (1 - done)
        dust.emitterPosition = CGPoint(x: end, y: bounds.midY)
        let run = CABasicAnimation(keyPath: "emitterPosition.x")
        run.fromValue = start
        run.toValue = end
        run.duration = left
        dust.add(run, forKey: "run")
        layer?.addSublayer(dust)
        steam = dust
    }

    /// The ring squares off into a checkbox, is ticked, and fades away.
    func tickOff() {
        guard isDoomed, ring.count == 2 else { return }
        steam?.birthRate = 0
        func box(_ side: CGFloat, _ radius: CGFloat) -> CGPath {
            CGPath(roundedRect: CGRect(x: -side / 2, y: -side / 2, width: side, height: side),
                   cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        ring[1].removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring[1].opacity = 0
        CATransaction.commit()
        let shape = ring[0]
        var ink = CGColor(gray: 0.5, alpha: 1)
        effectiveAppearance.performAsCurrentDrawingAppearance { ink = Palette.textSecondary.cgColor }
        shape.strokeColor = ink
        let square = CABasicAnimation(keyPath: "path")
        square.fromValue = box(11, 5.5)
        square.toValue = box(12, 3.5)
        square.duration = Motion.Time.normal
        square.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shape.path = box(12, 3.5)
        shape.add(square, forKey: "square")
        let tick = CAShapeLayer()
        let line = CGMutablePath()
        line.move(to: CGPoint(x: -3, y: 0))
        line.addLine(to: CGPoint(x: -1, y: -2.5))
        line.addLine(to: CGPoint(x: 3.2, y: 2.5))
        tick.path = line
        tick.fillColor = nil
        tick.strokeColor = ink
        tick.lineWidth = 1.6
        tick.lineCap = .round
        tick.lineJoin = .round
        shape.addSublayer(tick)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.beginTime = CACurrentMediaTime() + Motion.Time.fast
        draw.duration = Motion.Time.fast
        draw.fillMode = .backwards
        tick.add(draw, forKey: "draw")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + Motion.Time.slower
        fade.duration = Motion.Time.normal
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        shape.add(fade, forKey: "fade")
    }

    /// The agent is at work in this space: the «⋯» stands out without hover.
    private(set) var thinkingAgent = false

    /// An agent is at work in this space: the «⋯» comes and goes as the signs
    /// in the buttons change (owner 2026-12-23), and its dots light up in
    /// turn. Dots already standing under the mouse only start, or stop.
    func think(_ on: Bool) {
        layer?.mask = nil
        let stood = dotsShown
        thinkingAgent = on
        more.agentWork(on)
        if dotsShown != stood {
            let shown = dotsShown
            Glide.stop(more, "alpha")
            more.alphaValue = 1
            more.pop(shown) { [weak self] in
                guard let self, !self.dotsShown else { return }
                Glide.stop(self.more, "alpha")
                self.more.alphaValue = 0
            }
        }
        stepBadge()
        needsLayout = true
    }

    /// A call in this space came back wrong: the dots wiggle once, the work
    /// goes on (owner 2026-12-17).
    func agentError() {
        more.agentError()
    }

    func revive() {
        guard isDoomed else { return }
        isDoomed = false
        let dust = steam
        steam = nil
        dust?.birthRate = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dust?.removeFromSuperlayer() }
        ring.forEach { $0.removeFromSuperlayer() }
        ring = []
        Glide.alpha(badge, to: 1, law: Motion.faster.eased)
        if dotsShown { Glide.alpha(more, to: 1, law: Motion.faster.eased) }
        // The name is written back from where the wipe had got to.
        if let wipe = label.layer?.mask as? CAGradientLayer {
            let from = wipe.presentation()?.position.x ?? wipe.position.x
            wipe.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated { self?.needsLayout = true }
            }
            wipe.position = .zero
            let back = CABasicAnimation(keyPath: "position.x")
            back.fromValue = from
            back.duration = Motion.Time.normal
            back.timingFunction = CAMediaTimingFunction(name: .easeOut)
            wipe.add(back, forKey: "back")
            CATransaction.commit()
        }
    }

    func show(_ name: String, _ color: NSColor) {
        label.stringValue = name
        rest = color
        tint()
        needsLayout = true
    }

    /// A nameless tab has no mask: while the dots stand over it the badge
    /// steps aside — dims to a whisper and blurs 2 pt, both ways eased
    /// (owner 2026-12-18).
    /// The open space's ink, or a resting one's.
    func inked(_ open: Bool) {
        rest = open ? Palette.textPrimary : Palette.textSecondary
        tint()
    }

    /// A new name, the ink as it was.
    func rename(_ name: String) { show(name, rest) }

    private func stepAside() {
        let dots = dotsShown
        // The dots' fade is every tab's own; the badge steps aside only on
        // a nameless one.
        // Caught on their way out, they turn back.
        if dots, more.isLeaving { more.pop(true) {} }
        Glide.alpha(more, to: dots ? 1 : 0, law: Motion.faster.eased)
        stepBadge()
    }

    private func stepBadge() {
        let dots = dotsShown
        guard label.stringValue.isEmpty else { return }
        Glide.alpha(badge, to: dots ? 0.2 : 1, law: Motion.faster.eased)
        badge.stepAside(dots)
    }

    /// Static text: the colour never changes, only the opacity — 0.8 the
    /// idle tab, 1 under the mouse and on the open one; the плашка goes
    /// with it (owner 2026-12-15).
    /// Static text, always primary: the open tab and the one under the
    /// mouse stand at full ink; the idle ones go by opacity — the name a
    /// touch quieter than its плашка (owner 2026-12-15). Nothing depends
    /// on the window's key state.
    private func tint() {
        if label.textColor != Palette.textPrimary { label.textColor = Palette.textPrimary }
        let on = isHovered || rest == Palette.textPrimary
        label.alphaValue = on ? 1 : 0.6
        symbol?.alphaValue = on ? 1 : 0.6
        // On a nameless tab the badge answers to the step-aside's own fade;
        // a direct set here would jump it.
        if !label.stringValue.isEmpty { badge.alphaValue = on ? 1 : 0.9 }
    }

    /// Slides in from the right edge to end just short of the button's
    /// middle; longer than Rex's 22 pt (owner 2026-12-13).
    private static let fadeLength: CGFloat = 32
    private static let glide: CFTimeInterval = Motion.Time.fast

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        badge.frame = NSRect(
            x: badgeLeft, y: (bounds.height - Self.badgeSize.height) / 2,
            width: Self.badgeSize.width, height: Self.badgeSize.height
        )
        symbol?.frame = badge.frame
        label.frame = NSRect(
            x: badge.frame.maxX + Self.labelPad, y: (bounds.height - height) / 2 + 1,
            width: labelWidth, height: height
        )
        // Concentric with the tab's round end.
        let side: CGFloat = 22
        let inset = (bounds.height - side) / 2
        // A nameless tab keeps the dots' own seat, just wider: same 4 pt
        // inset as the usual button, but no fill of its own — the dimming
        // badge and the dots carry the hover (owner 2026-12-18).
        more.frame = label.stringValue.isEmpty
            ? bounds.insetBy(dx: inset, dy: inset)
            : NSRect(x: bounds.width - inset - side, y: inset, width: side, height: side)
        more.showsFill = !label.stringValue.isEmpty
        if rowSign != nil {
            more.frame = NSRect(
                x: bounds.width - dotsInset - dotsSide, y: (bounds.height - dotsSide) / 2,
                width: dotsSide, height: dotsSide
            )
            more.showsFill = true
        }
        slideFade()
    }

    /// The mask is always on: black over the whole name, its fade parked past
    /// the end, so it can slide in and out instead of jumping.
    private func slideFade() {
        if isDoomed {
            // A tab rebuilt while it goes was not laid out when the wipe began.
            if let wipe = label.layer?.mask { wipe.bounds.size.height = label.bounds.height }
            return
        }
        // While the name is being written back the wipe stays on.
        if label.layer?.mask?.animation(forKey: "back") != nil { return }
        let wide = textWidth + Self.fadeLength
        // A name that stops short of the button is left alone.
        let room = max(0, more.frame.minX - label.frame.minX)
        // The name makes room for the dots only when they stand: during the
        // dwell the mask keeps its parked seat (owner 2026-12-18).
        let end = dotsShown && textWidth > room + 2 ? room : fullWidth > textWidth + 0.5 ? textWidth : wide
        let frame = CGRect(x: end - wide, y: 0, width: wide, height: label.bounds.height)
        let fresh = label.layer?.mask !== fade
        CATransaction.begin()
        CATransaction.setDisableActions(fresh || window == nil)
        CATransaction.setAnimationDuration(Self.glide)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: Double(textWidth / wide)), 1]
        fade.frame = frame
        label.layer?.mask = fade
        CATransaction.commit()
    }

    /// Where the dots take clicks: their own seat, and on a nameless tab the
    /// pill's middle — the edges stay the tab's, a click there picks it.
    private var dotsZone: NSRect {
        guard label.stringValue.isEmpty, rowSign == nil else { return more.frame }
        let side: CGFloat = 22
        return NSRect(x: (bounds.width - side) / 2, y: 0, width: side, height: bounds.height)
    }

    /// Only the dots take clicks, and only while they show.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // The dots take a click only while they stand: the hover flag alone
        // can lag behind a row scrolled under a still hand, and then an
        // invisible «⋯» would steal the tab's click.
        guard dotsShown, hit === more, let window else { return nil }
        // A list's row gets no hit under a still hand that it did not scroll.
        if rowSign != nil { return hit }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return dotsZone.contains(pointer) ? hit : nil
    }

    /// The dots show and the point of the window is on them.
    func isOnDots(_ point: NSPoint) -> Bool {
        dotsShown && more.frame.contains(convert(point, from: nil))
    }

    @objc private func showMore() { onMore?() }
}

/// Specks that drift off and up, thinning as they go.
@MainActor
private enum Dust {
    private static let speck: CGImage? = {
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(CGColor(gray: 1, alpha: 1))
        context?.fillEllipse(in: CGRect(x: 0, y: 0, width: 4, height: 4))
        return context?.makeImage()
    }()

    static func emitter(size: CGSize, color: NSColor, in appearance: NSAppearance) -> CAEmitterLayer {
        let cell = CAEmitterCell()
        cell.contents = speck
        cell.contentsScale = 2
        cell.scale = 0.7
        cell.scaleRange = 0.4
        cell.scaleSpeed = -0.4
        cell.lifetime = 0.9
        cell.lifetimeRange = 0.3
        cell.velocity = 16
        cell.velocityRange = 12
        cell.emissionLongitude = .pi / 5
        cell.emissionRange = .pi / 3
        cell.yAcceleration = 18
        cell.xAcceleration = 10
        cell.alphaSpeed = -1
        appearance.performAsCurrentDrawingAppearance {
            cell.color = color.cgColor
        }
        let layer = CAEmitterLayer()
        layer.emitterSize = size
        layer.emitterCells = [cell]
        return layer
    }
}

private final class BadgeSign: ObservableObject {
    @Published var symbol = SpaceIcons.standard
    @Published var animatesIcon = true
    /// Bumped when an icon pick lands; the bump drives the system bounce.
    @Published var bounce = 0
    /// The tab's place while ⌘ is down: the sign reads it instead of the
    /// icon (owner 2026-12-18).
    @Published var number: Int?
    /// How many times the tabs' size the plate is.
    @Published var scale: CGFloat = 1
}

private struct BadgeSignView: View {
    @ObservedObject var sign: BadgeSign

    var body: some View {
        // The glyph sits in its own box, centred by hand (`SpaceIcons.box`),
        // and walks by the ink's mass onto the plate's middle. While ⌘ is
        // down the figure stands in its place, straight and centred.
        let size = 8.5 * sign.scale
        let box = SpaceIcons.box(of: sign.symbol, size: size, weight: .semibold)
        let shift = SpaceIcons.opticalOffset(
            sign.symbol, size: size, weight: .semibold, byMass: sign.scale <= 1
        )
        Group {
            if let number = sign.number {
                Text("\(number)")
                    .font(.system(size: 11 * sign.scale, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: sign.symbol)
                    .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: sign.bounce)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: box.width, height: box.height)
                    .offset(shift)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity) // dead centre of the plate
        // The sign fades over (owner 2026-12-15): no swap queue, the
        // last change wins at once, however fast the mouse travels.
        // Flattened first: fading under the plate's blend made it
        // blink, as `SwapIcon` says.
        .compositingGroup()
        .contentTransition(.opacity)
        .animation(sign.animatesIcon ? .easeInOut(duration: Motion.Time.fast) : nil, value: sign.symbol)
        .animation(.easeInOut(duration: Motion.Time.fast), value: sign.number)
    }
}

/// The plate the board's miniature will sit in (the owner draws the icon),
/// measured off the owner's 2x screenshot of Rex (2026-12-13), in four parts:
/// a 0.5 pt ring of shade outside, a flat bluish face 20×16, a radial glow
/// hanging from the top edge's middle (twice as wide as tall), and a 0.5 pt
/// rim 0.5 pt inside the face, brightest along the top.
/// The space's плашка; the sidebar's rows wear the same one.
final class BadgeView: NSView {
    /// The tabs' and the sidebar's plate is this high; a bigger one (the
    /// archive's card) is the same plate grown, corners and sign with it.
    private static let height: CGFloat = 17
    static func radius(height: CGFloat) -> CGFloat {
        height >= Layout.titleCheckboxSize ? Layout.titleCheckboxRadius : 6 * height / Self.height
    }
    private var radius: CGFloat { bounds.height > 0 ? Self.radius(height: bounds.height) : 6 }
    /// The space's colour; none is the grey measured off Rex.
    var tint: NSColor? {
        didSet { needsDisplay = true }
    }

    /// The next colour comes across the face behind a soft edge, quick
    /// enough to keep up with the swatches (owner 2026-12-15): the old
    /// face, as it stands now, is wiped off over the new one.
    func wipe() {
        guard window != nil, bounds.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let shot = bitmapImageRepForCachingDisplay(in: bounds)
        else { return }
        wantsLayer = true
        layer?.sublayers?.filter { $0.name == "wipe" }.forEach { $0.removeFromSuperlayer() }
        cacheDisplay(in: bounds, to: shot)
        let old = CALayer()
        old.name = "wipe"
        old.frame = bounds
        old.contents = shot.cgImage
        old.zPosition = 1
        let edge = CAGradientLayer()
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        // The edge is steep: at the fast time the slide only reads when
        // the band is narrow (owner 2026-12-15).
        edge.locations = [0, 0.15]
        // Clear, the soft edge, then solid: it slides off to the right.
        let wide = bounds.width * 2.5
        edge.frame = CGRect(x: bounds.width, y: 0, width: wide, height: bounds.height)
        old.mask = edge
        layer?.addSublayer(old)
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -wide * 0.4 + wide / 2
        run.toValue = bounds.width + wide / 2
        run.duration = Motion.Time.fast
        run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        edge.add(run, forKey: "run")
        CATransaction.commit()
    }

    /// The pop: the plate swells about its centre and settles, as the
    /// space disc does (owner 2026-12-15). The scale rides the layer's
    /// transform with the actions off — through the frame it would chase
    /// itself through the layer's own animation and never be seen.
    private var swell: CGFloat = 1 {
        didSet {
            guard let layer = layer, swell != oldValue else { return }
            // About the middle, wherever AppKit keeps the anchor.
            let dx = bounds.width * (0.5 - layer.anchorPoint.x)
            let dy = bounds.height * (0.5 - layer.anchorPoint.y)
            var shape = CATransform3DMakeTranslation(dx, dy, 0)
            shape = CATransform3DScale(shape, swell, swell, 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DTranslate(shape, -dx, -dy, 0)
            CATransaction.commit()
        }
    }

    /// Popped when a pick lands (owner 2026-12-15): the plate swells and
    /// falls back on the bouncy spring. With an icon pick the sign bounces
    /// inside it too, as the space disc's does.
    func bounce(iconBounces: Bool = false) {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        let grow: (CGFloat) -> Void = { [weak self] in self?.swell = $0 }
        Glide.value(self, "pop", from: swell, to: 1.22, law: Motion.fast.eased, apply: grow, done: { [weak self] in
            guard let self else { return }
            Glide.value(self, "pop", from: swell, to: 1, law: Motion.slow.bouncy1, apply: grow)
        })
        if iconBounces { sign.bounce += 1 }
    }

    /// The twin that stands over the sharp face while the dots cover it: the
    /// badge's own snapshot, blurred 2 pt (owner 2026-12-18). A plain fade,
    /// for the filter crossfade never rode.
    private let blurred = CALayer()

    /// Puts the blurred twin over the face, or takes it off; both ways a
    /// fade, opacity being the one property that always rides.
    func stepAside(_ on: Bool) {
        wantsLayer = true
        guard let layer = layer else { return }
        if on, bounds.width > 0, let shot = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: shot)
            blurred.frame = bounds
            blurred.contents = shot.cgImage
            blurred.zPosition = 2
            blurred.filters = Self.blur.map { [$0] }
            if blurred.superlayer == nil { layer.addSublayer(blurred) }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.Time.faster)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        blurred.opacity = on ? 1 : 0
        CATransaction.commit()
    }

    /// The small blur the twin carries. `CAFilter` has no Swift interface —
    /// the class itself is public on macOS, only the bindings are missing —
    /// so it comes up through the bridge; without it the twin is a plain
    /// copy and the step-aside stays a dim.
    private static let blur = BadgeView.filter(radius: 2)

    private static func filter(radius: Int) -> NSObject? {
        guard let kind = NSClassFromString("CAFilter") as? NSObject.Type,
              let any = kind.perform(NSSelectorFromString("filterWithName:"), with: "gaussianBlur")?
                  .takeRetainedValue() as? NSObject
        else { return nil }
        any.setValue(radius, forKey: "inputRadius")
        return any
    }

    var icon = SpaceIcons.standard {
        didSet {
            guard icon != oldValue else { return }
            showGlyph()
        }
    }

    /// The tab's place while ⌘ is down: the sign reads it instead of the
    /// icon (owner 2026-12-18).
    var number: Int? {
        didSet {
            guard number != oldValue else { return }
            sign.number = number
        }
    }

    var timer: PlateTimer? {
        didSet {
            guard timer != oldValue else { return }
            showGlyph()
            needsDisplay = true
        }
    }

    var animatesIcon = true {
        didSet { sign.animatesIcon = animatesIcon }
    }

    /// The sign stands in a view of its own, the same swap as everywhere
    /// (`SwapIcon`): only it changes, layer by layer, and the plate stays.
    private let sign = BadgeSign()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let host = NSHostingView(rootView: BadgeSignView(sign: sign))
        host.safeAreaRegions = []
        host.sizingOptions = []
        addSubview(host)
        showGlyph()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Room for the sign to shrink and grow, about the face's middle.
    override func layout() {
        super.layout()
        subviews.first?.frame = bounds.insetBy(dx: -4, dy: -4)
        let scale = bounds.height / Self.height
        if scale > 0, sign.scale != scale { sign.scale = scale }
    }

    private func showGlyph() {
        sign.symbol = switch timer {
        case .stopwatch: "stopwatch"
        case .pomodoro: "timer"
        case nil: icon
        }
    }

    /// The pomodoro's time gone darkens the face clockwise from the top; the
    /// glyph says what the space is doing.
    private func drawTimer(_ context: CGContext) {
        if case .pomodoro(let gone) = timer, gone > 0 {
            context.saveGState()
            context.addPath(TaskImages.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius).cgPath)
            context.clip()
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            let top: CGFloat = isFlipped ? -.pi / 2 : .pi / 2
            let turn = CGFloat(min(gone, 1)) * 2 * .pi
            context.move(to: centre)
            context.addArc(
                center: centre, radius: bounds.width, startAngle: top,
                endAngle: isFlipped ? top + turn : top - turn, clockwise: !isFlipped
            )
            context.closePath()
            context.setFillColor(CGColor(gray: 0, alpha: 0.45))
            context.fillPath()
            context.restoreGState()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // On white the plate is the same dark-lit face set in a white bezel
        // with a grey hairline round it, as Rex's (owner 2026-12-13).
        let paper = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        let dark = true
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        func round(_ inset: CGFloat) -> CGPath {
            // The face has its 6; the bezel is that much wider.
            let radius = self.radius + 0.5 - inset
            // Continuous corners, as Rex's.
            return TaskImages.continuous(bounds.insetBy(dx: inset, dy: inset), radius).cgPath
        }
        let top = isFlipped ? bounds.minY : bounds.maxY
        let bottom = isFlipped ? bounds.maxY : bounds.minY
        // 1. The ring: the same in both themes (owner 2026-12-13).
        context.addPath(round(0))
        // On white the ring is solid and crisp, a darker shade of the face; a
        // film of black read as a shadow (owner 2026-12-13).
        let edgeInk = paper
            ? tint?.blended(withFraction: 0.4, of: .black)?.cgColor ?? rgb(140, 140, 145)
            : CGColor(gray: 0, alpha: 0.24)
        context.setFillColor(edgeInk)
        context.fillPath()
        let lip: CGFloat = 0.5
        context.saveGState()
        context.addPath(round(lip))
        context.clip()
        // 2. The face: 44, 46, 50.
        // No colour is the picker's grey, as it looks on white, in both themes
        // (owner 2026-12-13).
        let shade = tint?.blended(withFraction: 0.3, of: .black)
        // The grey is lighter on white.
        let grey = paper ? rgb(174, 174, 178) : rgb(142, 142, 147)
        context.setFillColor(shade?.cgColor ?? grey)
        context.fill(bounds)
        // 3. The glow: ~100 under the top edge, gone exactly at the middle (owner 2026-12-13).
        context.saveGState()
        context.translateBy(x: bounds.midX, y: top)
        context.scaleBy(x: 2, y: 1)
        let light = dark ? (100.0, 102.0, 106.0) : (255.0, 255.0, 255.0)
        let lit = (tint ?? NSColor(cgColor: grey))?.blended(withFraction: 0.3, of: .white)?.cgColor
        let glow = CGGradient(colorsSpace: space,
                              colors: [lit ?? rgb(light.0, light.1, light.2),
                                       lit?.copy(alpha: 0) ?? rgb(light.0, light.1, light.2, 0)] as CFArray,
                              locations: [0, 1])!
        context.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                   endRadius: bounds.height / 2, options: [])
        context.restoreGState()
        // 4. The rim: white 27 % along the top, 11 % at the sides, 8 % below.
        let rim = round(lip + 0.75).copy(strokingWithWidth: 0.5, lineCap: .butt, lineJoin: .round, miterLimit: 1)
        context.addPath(rim)
        context.clip()
        // One rim for every colour, the grey too (owner 2026-12-13).
        let strengths: [CGFloat] = [0.5, 0.32, 0.28]
        let ink = { (alpha: CGFloat) in CGColor(gray: dark ? 1 : 0, alpha: alpha) }
        let edge = CGGradient(colorsSpace: space,
                              colors: strengths.map(ink) as CFArray,
                              locations: [0, 0.35, 1])!
        context.drawLinearGradient(edge, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
        context.restoreGState()
        drawTimer(context)
    }
}

/// «⋯» with a round fill of its own that fades in under the mouse.
final class DotsButton: HoverHoldButton {
    /// The pause under the mouse the dots wait out before standing: the
    /// first, quick click is always the row's own (owner 2026-12-18).
    static let dwell: TimeInterval = 0.7

    private let round = HoverFill(alpha: 0.06)

    init() {
        super.init(frame: .zero)
        // The default title "Button" never draws while the image stands;
        // the button draws nothing itself: the symbol view owns the dots,
        // so native symbol effects can play on it (owner 2026-12-17).
        title = ""
        imagePosition = .noImage
        isBordered = false
        symbol.image = Self.dotsImage()
        symbol.imageScaling = .scaleNone
        tint()
        toolTip = L10n.Space.actions
        addSubview(round, positioned: .below, relativeTo: nil)
        addSubview(symbol)
    }

    /// The dots, drawn by an image view: NSButton itself takes no symbol
    /// effects: the dots light up in turn while the agent works, wiggle on an
    /// error (owner 2026-12-17).
    private let symbol = NSImageView()

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The symbol view owns the drawing, not the clicks: without this it
        // answers first and the button never hears its own «⋯» (owner
        // 2026-12-18 — the dots died on the tabs not under the glass).
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    /// The agent is at work in this space.
    func agentWork(_ on: Bool) {
        symbol.removeAllSymbolEffects()
        guard on, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, symbol.image != nil else { return }
        // The dots light up one by one, the rest dimmed (owner 2026-12-17).
        symbol.addSymbolEffect(
            .variableColor.iterative.dimInactiveLayers,
            options: .repeat(.periodic(nil, delay: 0.4))
        )
    }

    /// On their way out.
    private(set) var isLeaving = false
    private var pops = 0

    /// The dots come, or go, as a button's sign does. `done` is the last
    /// one's only: one turned round midway does not end.
    func pop(_ on: Bool, done: @escaping () -> Void) {
        pops += 1
        let mine = pops
        isLeaving = !on
        IconSwap.pop(symbol, on) { [weak self] in
            guard let self, self.pops == mine else { return }
            self.isLeaving = false
            done()
            IconSwap.settle(self.symbol)
        }
    }

    /// A call came back wrong: a wiggle, once, the work goes on.
    func agentError() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, symbol.image != nil else { return }
        symbol.addSymbolEffect(.wiggle.clockwise, options: .repeat(.periodic(1)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        round.frame = bounds
        symbol.frame = bounds
    }

    /// Whether the fill shows under the mouse: the nameless tab takes it
    /// off — the dimming badge and the dots are hover enough (owner
    /// 2026-12-18).
    var showsFill = true

    override func hoverChanged() {
        tint()
        round.show(hovered && showsFill)
    }

    /// The face lost the pointer (a menu, a drag, another tab): the fill
    /// must not outlive it, however the exit event went missing (owner
    /// 2026-12-18).
    func dropFill() {
        hovered = false
    }

    private func tint() {
        contentTintColor = hovered ? Palette.iconHover : Palette.iconRest
        symbol.contentTintColor = contentTintColor
    }

    /// The ellipsis at bold weight; the point size is the image's current one.
    private static func dotsImage() -> NSImage? {
        guard let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: L10n.Space.actions) else { return nil }
        // Weight bold (owner 2026-12-17); the point size stays the default
        // (12 pt — the ink box 14×5 is unchanged).
        return image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .bold))
    }
}

/// A capsule of soft fill that comes and goes by fading.
final class HoverFill: NSView {
    private let strength: CGFloat
    private var on = false
    var radius: CGFloat?

    init(alpha: CGFloat) {
        strength = alpha
        super.init(frame: .zero)
        alphaValue = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ show: Bool, fading: Bool = true) {
        guard show != on else { return }
        on = show
        guard fading else {
            alphaValue = show ? 1 : 0
            return
        }
        // As quick both ways as every other hover (owner 2026-12-13).
        Glide.alpha(self, to: show ? 1 : 0, law: Motion.faster.eased)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = radius ?? bounds.height / 2
        NSColor.labelColor.withAlphaComponent(strength).setFill()
        NSBezierPath.smooth(bounds, radius: radius).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// CUSTOM-VIEW: подсветка места вставки при перетаскивании — нативного
/// контрола для ринга-обводки нет (исключение §6.1, как линии дерева).
/// The drop-target ring, in the hovered space's own colour; fades both ways
/// as quick as every hover (owner 2026-12-17).
final class DropRing: NSView {
    private(set) var on = false
    var color = Palette.accent {
        didSet { guard color != oldValue else { return }; needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        alphaValue = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ show: Bool) {
        guard show != on else { return }
        on = show
        Glide.alpha(self, to: show ? 1 : 0, law: Motion.faster.eased)
    }

    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = 2
        let rect = bounds.insetBy(dx: width / 2, dy: width / 2)
        let path = NSBezierPath.smooth(rect, radius: rect.height / 2)
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The dropdown's rows: an icon, a title, a fill under the mouse.
final class TabMenu: NSView {
    struct Row {
        enum Role { case plain, destructive }
        let symbol: String
        let title: String
        let role: Role
        let action: () -> Void
    }

    private static let inset: CGFloat = 6
    private static let row: CGFloat = 30
    private static let width: CGFloat = 196
    /// The swatches' band in their dropdown.
    private static let paletteRow: CGFloat = 40
    private static let rule: CGFloat = 1
    /// The agent-at-work info plate, its breath under it, and its air over.
    private static let banner: CGFloat = 24
    private static let bannerGap: CGFloat = 4
    private static let bannerPad: CGFloat = 6

    private enum Drop { case icon, color }

    /// The most the menu may grow while open: the icons' grid and the
    /// agent's plate.
    static var headroom: CGFloat {
        CGFloat((SpaceIcons.all.count + 5) / 6) * 30 + 16 + banner + bannerGap + bannerPad
    }

    private let shut: () -> Void
    private let tryColor: (UInt8?) -> Void
    private let pickColor: (UInt8) -> Void
    private let previewIcon: (String) -> Void
    private let pickIcon: (String) -> Void
    private let iconChosen: () -> Void
    private var sign: String
    private var picked: UInt8
    private var swatches: [Swatch] = []
    private var seats: [NSRect] = []
    /// The chosen sign on its way between its row and its cell.
    private let flyer = NSImageView()
    /// The held return to the space's own colour, cancelled when another
    /// swatch takes the pointer.
    private var revert: DispatchWorkItem?
    /// The plate while it stands.
    private var plate: NSView?
    /// The plate's seat; one pass places the world from it.
    private var plateLift: CGFloat = 0
    private var iconRow: TabMenuRow!
    private var colorRow: TabMenuRow!
    private let line = NSBox()
    private var actions: [TabMenuRow] = []
    /// The bands under the rows; each one reveals its content as it grows.
    private let iconShelf = DropShelf()
    private let colorShelf = DropShelf()
    /// Which dropdown is asked to stand, and how far each one is out.
    private var open: Drop?
    private var iconOut: CGFloat = 0
    private var colorOut: CGFloat = 0
    /// The glass follows every step through this single door.
    var onResize: ((NSSize) -> Void)?

    /// The plate as it stands in its seat: built the same for open and pour.
    private func makePlate(width: CGFloat) -> NSView {
        let info = NSView(frame: NSRect(
            x: Self.inset, y: Self.bannerPad,
            width: width - 2 * Self.inset, height: Self.banner
        ))
        info.wantsLayer = true
        info.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
        info.layer?.cornerRadius = GlassMenu.radius - 6
        info.layer?.cornerCurve = .continuous
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        let text = NSTextField(labelWithString: L10n.Space.agentWorking)
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, text])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        info.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: info.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: info.centerYAnchor),
        ])
        return info
    }

    init(
        _ rows: [Row], busy: Bool = false, color: UInt8, tryColor: @escaping (UInt8?) -> Void = { _ in },
        pick: @escaping (UInt8) -> Void,
        icon: (current: String, preview: (String) -> Void, pick: (String) -> Void, chosen: () -> Void),
        shut: @escaping () -> Void
    ) {
        self.shut = shut
        self.tryColor = tryColor
        pickColor = pick
        previewIcon = icon.preview
        pickIcon = icon.pick
        iconChosen = icon.chosen
        sign = icon.current
        picked = color
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 0))
        // While an agent works here the menu opens with a quiet plate of
        // info — no hover, no click; the chip says whose work it is
        // (owner 2026-12-18).
        if busy {
            let info = makePlate(width: Self.width)
            addSubview(info)
            plate = info
            plateLift = Self.bannerPad + Self.banner + Self.bannerGap
        }
        // The two dropdowns first, each showing what is worn now.
        iconRow = TabMenuRow(Row(symbol: sign, title: L10n.ColumnMenu.icon, role: .plain) {}, drops: true) {
            [weak self] in self?.toggle(.icon)
        }
        colorRow = TabMenuRow(Row(symbol: "circle.fill", title: "", role: .plain) {}, drops: true) {
            [weak self] in self?.toggle(.color)
        }
        showPicked()
        line.boxType = .separator
        actions = rows.map { row in
            TabMenuRow(row) { [weak self] in
                self?.shut()
                row.action()
            }
        }
        [iconRow, colorRow, line].forEach { addSubview($0) }
        actions.forEach { addSubview($0) }
        addSubview(iconShelf)
        addSubview(colorShelf)
        makeSwatches()
        flyer.isHidden = true
        addSubview(flyer)
        layoutAll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The rows' previews follow what is picked.
    private func showPicked() {
        let tint = SpacePalette.tint(picked)
        iconRow.preview(symbol: sign, tint: Palette.textPrimary)
        colorRow.preview(symbol: "circle.fill", tint: tint, title: SpacePalette.names[Int(picked)])
    }

    /// Everything stands from three numbers: the plate's seat and how far
    /// each dropdown is out. A dropdown opens a band under its row and the
    /// menu grows by it — in whole points, so nothing trembles.
    private func layoutAll() {
        let wide = Self.width - 2 * Self.inset
        var y = plateLift.rounded() + Self.inset
        iconRow.frame = NSRect(x: Self.inset, y: y, width: wide, height: Self.row)
        y += Self.row
        y += stand(iconShelf, at: y, out: iconOut)
        colorRow.frame = NSRect(x: Self.inset, y: y, width: wide, height: Self.row)
        y += Self.row
        y += stand(colorShelf, at: y, out: colorOut)
        line.frame = NSRect(x: 0, y: y + Self.inset, width: Self.width, height: Self.rule)
        y += 2 * Self.inset + Self.rule
        for view in actions {
            view.frame = NSRect(x: Self.inset, y: y, width: wide, height: Self.row)
            y += Self.row
        }
        ride()
        let height = y + Self.inset
        if height != frame.height {
            setFrameSize(NSSize(width: Self.width, height: height))
            onResize?(frame.size)
        }
    }

    /// The worn colour and the worn sign ride from their row's end down into
    /// their seats as the band opens, and back up as it shuts; everything
    /// else only fades where it stands.
    private func ride() {
        rideColor(min(max(colorOut, 0), 1))
        rideIcon(min(max(iconOut, 0), 1))
    }

    private func rideColor(_ out: CGFloat) {
        let away = out > 0.001
        colorRow.away = away
        guard let box = colorShelf.subviews.first else { return }
        for swatch in swatches {
            let seat = seats[Int(swatch.number)]
            let worn = swatch.number == picked
            guard worn, away, out < 0.999 else {
                if swatch.superview !== box { box.addSubview(swatch) }
                swatch.frame = seat
                swatch.ring = worn ? 1 : 0
                continue
            }
            // Out of the band's veil while it travels.
            if swatch.superview !== self { addSubview(swatch) }
            let home = colorRow.dot.offsetBy(dx: colorRow.frame.minX, dy: colorRow.frame.minY)
            swatch.frame = Self.between(home, seat.offsetBy(dx: 0, dy: colorShelf.frame.minY), out)
            swatch.ring = min(max((out - 0.7) / 0.3, 0), 1)
        }
    }

    private func rideIcon(_ out: CGFloat) {
        let grid = iconShelf.subviews.first as? IconGrid
        let seat = grid?.seat(of: sign)
        let riding = out > 0.001 && out < 0.999 && seat != nil
        iconRow.away = out > 0.001
        seat?.icon.isHidden = riding
        flyer.isHidden = !riding
        guard riding, let seat else { return }
        let home = iconRow.icon.frame.offsetBy(dx: iconRow.frame.minX, dy: iconRow.frame.minY)
        flyer.image = seat.icon.image
        flyer.contentTintColor = Palette.textPrimary
        flyer.frame = Self.between(home, seat.cell.offsetBy(dx: 0, dy: iconShelf.frame.minY), out)
    }

    private static func between(_ a: NSRect, _ b: NSRect, _ t: CGFloat) -> NSRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NSRect(
            x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
            width: mix(a.width, b.width), height: mix(a.height, b.height)
        )
    }

    /// Stands a band `out` of the way and says how tall it is.
    private func stand(_ shelf: DropShelf, at y: CGFloat, out: CGFloat) -> CGFloat {
        let t = min(max(out, 0), 1)
        let height = ((shelf.subviews.first?.frame.height ?? 0) * t).rounded()
        shelf.frame = NSRect(x: 0, y: y, width: Self.width, height: height)
        shelf.isHidden = height == 0
        shelf.reveal(t)
        return height
    }

    /// A row opens its dropdown and shuts the other; a second click folds it.
    private func toggle(_ which: Drop) {
        if open == which { return fold() }
        fold()
        open = which
        if which == .icon {
            // Built anew: the chosen sign's wash stands where it is now.
            iconShelf.subviews.forEach { $0.removeFromSuperview() }
            iconShelf.addSubview(makeIcons())
        }
        glide(which, to: 1)
    }

    private func fold() {
        guard let which = open else { return }
        open = nil
        revert?.cancel()
        revert = nil
        tryColor(nil)
        previewIcon(sign)
        glide(which, to: 0)
    }

    /// One value per dropdown with a spring each way, so a turn mid-way
    /// keeps where it is and how fast it goes.
    private func glide(_ which: Drop, to target: CGFloat) {
        let icon = which == .icon
        let law = DirectionalLaw(up: Motion.normal.eased, down: Motion.fast.eased, split: 0.5)
        Glide.value(self, icon ? "icons" : "colors", from: icon ? iconOut : colorOut, to: target, law: law, apply: { [weak self] value in
            guard let self else { return }
            if icon { iconOut = value } else { colorOut = value }
            layoutAll()
        }, done: nil)
    }

    private func makeIcons() -> NSView {
        // The sign is chosen in plain ink: the colour has its own row.
        let grid = IconGrid(
            SpaceIcons.all, current: sign, tint: Palette.textPrimary,
            // The preview only paints the plate; a hover is not a pick, it
            // keeps its hands off what is kept (owner 2026-12-15).
            preview: { [weak self] name in
                guard let self else { return }
                previewIcon(name ?? sign)
            },
            pick: { [weak self] name in
                guard let self else { return }
                sign = name
                pickIcon(name)
                // A real pick, not the hover preview: only here the plate
                // is tossed (owner 2026-12-15).
                iconChosen()
                showPicked()
                fold()
            }
        )
        return grid
    }

    private func makeSwatches() {
        let box = DropContent(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.paletteRow))
        // As wide as the tab's «⋯» button.
        let side: CGFloat = 22
        let left = Self.inset + TabMenuRow.lead
        let step = (Self.width - 2 * left - side) / CGFloat(SpacePalette.count - 1)
        for number in 0..<UInt8(SpacePalette.count) {
            let swatch = Swatch(number) { [weak self] in
                guard let self else { return }
                revert?.cancel()
                revert = nil
                ripple(from: seats[Int(number)].offsetBy(dx: 0, dy: colorShelf.frame.minY), number)
                picked = number
                pickColor(number)
                showPicked()
                fold()
            }
            swatch.onHover = { [weak self] inside in
                guard let self, open == .color else { return }
                if inside {
                    // Another swatch took the pointer: the return is off.
                    revert?.cancel()
                    revert = nil
                    tryColor(number)
                } else {
                    // Crossing a gap lands on the next swatch before this
                    // runs, so the own colour never flashes through
                    // (owner 2026-12-15).
                    let step = DispatchWorkItem { [weak self] in self?.tryColor(nil) }
                    revert = step
                    DispatchQueue.main.asyncAfter(deadline: .now() + Motion.Time.faster, execute: step)
                }
            }
            swatch.ring = number == picked ? 1 : 0
            swatch.frame = NSRect(
                x: left + CGFloat(number) * step, y: (Self.paletteRow - side) / 2,
                width: side, height: side
            )
            // Half a step over the gaps, the whole band over and under.
            swatch.pad = NSSize(width: max(0, (step - side) / 2), height: (Self.paletteRow - side) / 2)
            swatches.append(swatch)
            seats.append(swatch.frame)
            box.addSubview(swatch)
        }
        colorShelf.addSubview(box)
    }

    /// A circle of the picked colour spreads from the click and melts.
    private func ripple(from frame: NSRect, _ number: UInt8) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let wave = Ripple(frame: frame.insetBy(dx: -frame.width, dy: -frame.height))
        wave.color = SpacePalette.tint(number)
        addSubview(wave)
        Glide.value(wave, "ripple", from: 0, to: 1, law: Motion.slow.eased, apply: { [weak wave] value in
            wave?.spread = value
        }, done: { [weak wave] in wave?.removeFromSuperview() })
    }

    /// The agent stopped while the menu stood: the plate fades as the menu
    /// pours itself shut — everything rides up and the height animates
    /// away, the way the settings' islands do (owner 2026-12-18).
    func agentStopped() {
        guard plate != nil else { return }
        let full = Self.bannerPad + Self.banner + Self.bannerGap
        Glide.value(self, "plate", from: full, to: 0, law: Motion.normal.eased, apply: { [weak self] value in
            guard let self else { return }
            plateLift = value
            plate?.alphaValue = value / full
            layoutAll()
        }, done: { [weak self] in
            self?.plate?.removeFromSuperview()
            self?.plate = nil
        })
    }

    /// The mirror: the agent started while the menu stood — the plate pours
    /// in, everything rides down and the height grows (owner 2026-12-18).
    func agentStarted() {
        guard plate == nil else { return }
        let info = makePlate(width: frame.width)
        info.alphaValue = 0
        addSubview(info)
        plate = info
        let full = Self.bannerPad + Self.banner + Self.bannerGap
        Glide.value(self, "plate", from: 0, to: full, law: Motion.normal.eased, apply: { [weak self] value in
            guard let self else { return }
            plateLift = value
            info.alphaValue = value / full
            layoutAll()
        }, done: nil)
    }

    /// Shut with the pointer still on a try: the space's own comes back.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window == nil, self.window != nil else { return }
        revert?.cancel()
        revert = nil
        tryColor(nil)
        previewIcon(sign)
    }

    override var isFlipped: Bool { true }
}

/// CUSTOM-VIEW: the click's wave; AppKit has no control for it. Its middle
/// third is where the clicked circle stands.
private final class Ripple: NSView {
    var color = NSColor.clear
    var spread: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = min(max(spread, 0), 1)
        let inset = bounds.width / 3 * (1 - t)
        color.withAlphaComponent(0.5 * (1 - t)).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Clips a band's content while it grows and unveils it from the top down
/// through a soft edge.
private final class DropShelf: NSView {
    private let veil = CAGradientLayer()
    /// How much of the band's height the soft edge takes.
    private static let soft = 0.5

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        veil.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func reveal(_ t: CGFloat) {
        subviews.first?.alphaValue = t
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard t < 1, let layer else {
            self.layer?.mask = nil
            return
        }
        let flipped = layer.contentsAreFlipped()
        veil.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        veil.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        let edge = Double(t) * (1 + Self.soft)
        veil.locations = [0, NSNumber(value: edge - Self.soft), NSNumber(value: edge)]
        veil.frame = bounds
        layer.mask = veil
    }
}

private final class DropContent: NSView {
    override var isFlipped: Bool { true }
}

/// The sign on a space's plate, kept by the space's id.
enum SpaceIcons {
    static let key = "cherry.spaceIcons"
    static let standard = "square.stack.fill"
    static let all = [
        standard, "briefcase.fill", "house.fill", "star.fill", "bolt.fill", "flag.fill",
        "book.fill", "hammer.fill", "paintbrush.fill", "gamecontroller.fill", "heart.fill", "leaf.fill",
    ]
    static var chosen: [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }
    static func of(_ id: String) -> String { chosen[id] ?? standard }
    static func set(_ name: String, for id: String) {
        var icons = chosen
        icons[id] = name
        UserDefaults.standard.set(icons, forKey: key)
    }

    /// The glyph's own box: the size NSImage reports for the symbol at
    /// this point size and weight.
    static func box(of name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGSize {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let image = base.withSymbolConfiguration(.init(pointSize: size, weight: weight))
        else { return CGSize(width: size, height: size) }
        return image.size
    }

    /// The shift that puts the glyph's optical centre on the container's
    /// centre (owner 2026-12-17: every icon centred, by one rule, no hand
    /// moves). The optical centre is halfway between the ink's mass and the
    /// middle of its outline: by mass alone a bottom-heavy sign (the house)
    /// rode high in a circle (owner 2026-12-19). Renders the glyph once and
    /// returns how far the box's centre sits from that point: x right+, y down+
    /// (SwiftUI). Cached: the set of icons is fixed.
    /// `appKit` says who draws it: an `NSImageView` and SwiftUI's `Image`
    /// place the same symbol differently (both sat it left of where its box
    /// says), so the glyph is weighed as its own renderer lays it.
    @MainActor
    static func opticalOffset(
        _ name: String, size: CGFloat, weight: NSFont.Weight = .regular, appKit: Bool = false,
        byMass: Bool = true
    ) -> CGSize {
        let id = "\(name)|\(size)|\(weight.rawValue)|\(appKit)|\(byMass)"
        if let hit = opticalOffsets[id] { return hit }
        // Eight times over: the shift lands on an eighth of a point. Room
        // round the glyph's box, so nothing is cut.
        let scale: CGFloat = 8
        let glyph = Self.box(of: name, size: size, weight: weight)
        let box = CGSize(width: glyph.width + 8, height: glyph.height + 8)
        let wide = Int(box.width * scale)
        let high = Int(box.height * scale)
        guard let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ),
              let bytes = rep.bitmapData
        else { return .zero }
        rep.size = box
        if appKit {
            guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
                  let image = base.withSymbolConfiguration(.init(pointSize: size, weight: weight))
            else { return .zero }
            let view = NSImageView(frame: NSRect(x: 4, y: 4, width: glyph.width, height: glyph.height))
            view.imageScaling = .scaleNone
            view.image = image
            // Solid: untinted, a symbol's pale layers fall under the outline.
            view.contentTintColor = .black
            let host = NSView(frame: NSRect(origin: .zero, size: box))
            host.addSubview(view)
            host.cacheDisplay(in: host.bounds, to: rep)
        } else {
            let renderer = ImageRenderer(content: Image(systemName: name)
                .font(.system(size: size, weight: weight == .semibold ? .semibold : .regular))
                .foregroundStyle(.black)
                .frame(width: glyph.width, height: glyph.height)
                .frame(width: box.width, height: box.height))
            renderer.scale = scale
            guard let drawn = renderer.cgImage, let context = NSGraphicsContext(bitmapImageRep: rep)
            else { return .zero }
            context.cgContext.draw(drawn, in: CGRect(origin: .zero, size: box))
        }
        // The rep's rows read from the top; the ink is weighed by alpha,
        // so a chimney counts as much as the eye gives it.
        var massX: CGFloat = 0, massY: CGFloat = 0, mass: CGFloat = 0
        var left = wide, right = 0, top = high, bottom = 0
        let stride = rep.bytesPerRow
        for y in 0..<high {
            let row = bytes + y * stride
            for x in 0..<wide {
                let a = CGFloat(row[x * 4 + 3])
                guard a > 0 else { continue }
                massX += CGFloat(x) * a; massY += CGFloat(y) * a; mass += a
                // Half-covered and up: the outline the eye sees.
                guard a >= 128 else { continue }
                left = min(left, x); right = max(right, x + 1)
                top = min(top, y); bottom = max(bottom, y + 1)
            }
        }
        guard mass > 0 else { return .zero }
        // Sideways the outline alone: by mass the signs sat left to the eye
        // (owner 2026-12-19). +0.5: a pixel's middle, not its corner.
        let inkX = CGFloat(left + right) / 2 / scale
        // On a big plate the eye measures the margins, so the outline alone.
        let middleY = CGFloat(top + bottom) / 2
        let inkTopY = (byMass ? (massY / mass + 0.5 + middleY) / 2 : middleY) / scale
        let shift = CGSize(width: box.width / 2 - inkX, height: box.height / 2 - inkTopY)
        opticalOffsets[id] = shift
        return shift
    }

    /// Main thread only: every caller renders and reads in a view body.
    private nonisolated(unsafe) static var opticalOffsets: [String: CGSize] = [:]
}

/// Whether a space's plate colour is the accent of everything opened from it;
/// off, the one picked in the settings stays.
@MainActor
enum SpaceAccent {
    static let key = "cherry.spaceAccentOn"
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Paints the open space's accent; redraws only when it changes.
    static func apply(_ spaces: [SpaceInfo], current: String) {
        let color = spaces.first { $0.id == current && isOn }
            .map { SpacePalette.tint($0.color) }
        guard color != Palette.spaceAccent else { return }
        Palette.spaceAccent = color
        // One atomic pass: every layer lands within the same frame, nothing
        // blinks between the old accent and the new (owner 2026-12-16).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        NSApp?.windows.compactMap(\.contentView).forEach(redraw)
        CATransaction.commit()
    }
}

/// The plate's colours: grey first, then five.
enum SpacePalette {
    private static let colors: [NSColor] = [
        .systemBlue, .systemGreen, .systemOrange, .systemRed, .systemPurple,
    ]
    static var count: Int { colors.count + 1 }
    static func color(_ number: UInt8) -> NSColor? {
        number == 0 || Int(number) > colors.count ? nil : colors[Int(number) - 1]
    }
    /// The space's own colour — the one mapping every space tint follows;
    /// a space without a colour is grey.
    static func tint(_ number: UInt8) -> NSColor {
        color(number) ?? .systemGray
    }
    static var names: [String] { L10n.Space.names }
}



private final class Swatch: NSView {
    let number: UInt8
    var onHover: ((Bool) -> Void)?
    /// How much of the chosen ring it wears, 0 to 1.
    var ring: CGFloat = 0 {
        didSet { if ring != oldValue { needsDisplay = true } }
    }
    /// How far the hover zone reaches past the circle: across the gaps, so
    /// the preview never falls back to the space's own colour between the
    /// swatches (owner 2026-12-15).
    var pad: NSSize = .zero
    /// Under the mouse the circle yields a step: darker on light, lighter
    /// on dark — the system's own (owner 2026-12-15).
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            // The step comes in softly, as everything in the menu does.
            if window != nil {
                let fade = CATransition()
                fade.duration = Motion.Time.faster
                wantsLayer = true
                layer?.add(fade, forKey: "hover")
            }
            needsDisplay = true
        }
    }
    private let action: () -> Void

    init(_ number: UInt8, action: @escaping () -> Void) {
        self.number = number
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(SpacePalette.names[Int(number)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds.insetBy(dx: -pad.width, dy: -pad.height),
            options: [.mouseEnteredAndExited, .activeAlways], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        onHover?(true)
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        onHover?(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The ring stays inside the 22, so every circle takes the same room.
        let base = SpacePalette.color(number) ?? .systemGray
        // Under the mouse the circle yields a step: darker on light,
        // lighter on dark (owner 2026-12-15). DESIGN-TODO: the step's size
        // — no value in the layout.
        if hovered {
            let onLight = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
            let ink = base.usingColorSpace(.sRGB) ?? base
            let stepped = ink.blended(withFraction: 0.15, of: onLight ? .black : .white) ?? ink
            stepped.setFill()
        } else {
            base.setFill()
        }
        NSBezierPath(ovalIn: bounds.insetBy(dx: 3.5 * ring, dy: 3.5 * ring)).fill()
        guard ring > 0 else { return }
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
        circle.lineWidth = 1.5
        Palette.textPrimary.withAlphaComponent(ring).setStroke()
        circle.stroke()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

private final class TabMenuRow: HoverView {
    /// Where the icon's 22 slot (16 and 3 around) starts in the row.
    static let lead: CGFloat = 6
    private let fill = HoverFill(alpha: 0.055)
    fileprivate let icon = NSImageView(frame: NSRect(x: TabMenuRow.lead + 3, y: 7, width: 16, height: 16))
    private let title: NSTextField
    init(_ row: TabMenu.Row, drops: Bool = false, action: @escaping () -> Void) {
        title = NSTextField(labelWithString: row.title)
        super.init(frame: NSRect(x: 0, y: 0, width: 184, height: 30))
        onClick = action
        let color: NSColor = row.role == .destructive ? .systemRed : Palette.textPrimary
        fill.frame = bounds
        // The row is widened to the menu after this.
        fill.autoresizingMask = [.width, .height]
        fill.radius = GlassMenu.radius - 6
        addSubview(fill)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        addSubview(icon)
        title.font = .systemFont(ofSize: 13)
        title.textColor = color
        title.frame = NSRect(x: Self.lead + 23, y: 6, width: 135, height: 17)
        addSubview(title)
        if drops {
            // A dropdown shows what is worn now at its right end.
            title.frame.origin.x = Self.lead + 3
            icon.frame.origin.x = bounds.width - Self.lead - 19
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(row.title)
    }

    /// The preview's circle, and whether it is away in the band below.
    var dot: NSRect { icon.frame.insetBy(dx: 1, dy: 1) }
    var away = false {
        didSet { icon.isHidden = away }
    }

    func preview(symbol: String, tint: NSColor, title text: String? = nil) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
        if let text { title.stringValue = text }
        setAccessibilityLabel(title.stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // The menu is up over a window that may not be the active one.
    override var trackingOptions: NSTrackingArea.Options {
        [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
    }
    override func hoverChanged() { fill.show(hovered, fading: false) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
}

/// Never drags the window; a right click opens its menu (the toolbar would
/// otherwise take it).
final class TabButton: NSButton {
    var onRightClick: (() -> Void)?
    var onPress: ((NSEvent) -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    /// True when the press was a drag, not a click.
    var onRelease: (() -> Bool)?

    override func mouseDown(with event: NSEvent) {
        // A strip that carries its tabs takes the press whole; a plain row
        // (the settings', owner 2026-12-17) lets the button click natively.
        guard let onPress else { return super.mouseDown(with: event) }
        onPress(event)
    }
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    override func mouseUp(with event: NSEvent) {
        if onRelease?() == true { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
    }
    var isCurrent = false
    /// The soft fill under the mouse.
    var showsFill = false {
        didSet { fill.show(showsFill) }
    }
    let fill = HoverFill(alpha: 0.07)
    /// The ring a dragged task paints around its drop target.
    let ring = DropRing()

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        if fill.superview == nil { addSubview(fill, positioned: .below, relativeTo: nil) }
        fill.frame = bounds
        if ring.superview == nil { addSubview(ring, positioned: .above, relativeTo: nil) }
        ring.frame = bounds
    }

    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
}

/// The ground of the board, coming up wherever the row's mask lets go.
private final class MeltView: NSView {
    private let ramp = CAGradientLayer()
    private var inks: [CGFloat] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(ramp)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ mask: CAGradientLayer?, height: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let mask, let colors = mask.colors as? [CGColor] else { return isHidden = true }
        isHidden = false
        frame = NSRect(x: mask.frame.minX, y: -TabScroller.spill, width: mask.frame.width, height: height)
        ramp.frame = CGRect(origin: .zero, size: frame.size)
        ramp.startPoint = mask.startPoint
        ramp.endPoint = mask.endPoint
        ramp.locations = mask.locations
        inks = colors.map(\.alpha)
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ramp.colors = inks.map { Palette.contentBG.withAlphaComponent(1 - $0).cgColor }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }
}

/// Holds the tabs; clicks on nothing fall through to the glass.
final class StripView: NSView {
    override var isFlipped: Bool { true }

    /// The plate under the open tab, in the strip's own coordinates.
    weak var glass: NSView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // The open tab's every view lies over the glass and took its press,
        // so the glass never answered: whatever the point lands on — the
        // face, the icon's hosting view, the name — let it through (the
        // plate opens the menu for a press on the dots).
        var view = hit
        while let next = view, !(next is TabButton) { view = next.superview }
        guard let button = view as? TabButton else { return hit === self ? nil : hit }
        // Only while the glass is there to take it: a tab just picked waits
        // for its plate, and a press let through fell on bare views, which
        // drag the window by the tabs (owner 2026-12-22).
        if button.isCurrent, glass?.frame.contains(point) ?? false { return nil }
        // On another tab the button answers whole: its own views (the icon's
        // hosting view, the name) would eat the click, and the pick would
        // never land.
        return hit is DotsButton ? hit : button
    }
}

/// The same interactive glass the header buttons are made of. It draws the
/// open tab's face, placed against its own movement, so the name stands
/// still as it slides.
final class TabPlate: NSView {
    private let surface: NSView
    private let content = PlateContent()
    /// The open tab's own face, living inside the glass only while the glass
    /// rides over the strip; at rest it stands in its button, in true ink.
    /// Any view the strip calls its face — the spaces' and the settings'
    /// alike (owner 2026-12-17).
    private(set) var hosted: NSView?
    private var hostedAt = 0
    private var spots: [NSRect] = []
    var onRightClick: (() -> Void)?
    /// A plate that is only drawn: the pointer goes through it.
    var passes = false
    var onPress: ((NSEvent) -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    var onRelease: ((NSEvent) -> Void)?
    /// The pill's own corner radius; `nil` is the capsule (half the height).
    /// The settings' square tabs ride a round-cornered pill (owner 2026-12-17).
    var pillRadius: CGFloat?

    override func mouseDown(with event: NSEvent) { onPress?(event) }
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    override func mouseUp(with event: NSEvent) { onRelease?(event) }

    /// The glass's own views would let a press fall through to the window,
    /// which then moved instead of the tab.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if passes { return nil }
        // Inside the glass, so that it feels the touch itself; the press
        // climbs from there to the plate.
        let hit = super.hitTest(point)
        return hit == nil || hit is DotsButton ? hit : content
    }

    /// The glass takes its new size at once, not at the next layout.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
        content.frame = bounds
        CATransaction.commit()
    }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            ButtonGlass.dress(glass)
            glass.contentView = content
            // The pill's glass is a background for the open tab's controls,
            // like the header's glass buttons: it is interactive.
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.state = .active
            effect.wantsLayer = true
            effect.addSubview(content)
            surface = effect
        }
        super.init(frame: frame)
        addSubview(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Takes the face in — `nil` empties the glass. The face's previous
    /// owner is returned to its button by the caller, in the same instant,
    /// so nothing is seen to move.
    func host(_ face: NSView?, at index: Int) {
        hosted = face
        hostedAt = index
        if let face { content.addSubview(face) }
        pin()
    }

    func place(_ spots: [NSRect]) {
        self.spots = spots
        pin()
    }

    /// The face that travels with the glass instead of standing still under it.
    var held: Int? {
        didSet {
            if let held { hostedAt = held }
            pin()
        }
    }

    private func pin() {
        guard let face = hosted, spots.indices.contains(hostedAt) else { return }
        let at = spots[hostedAt]
        // The glass counts from its foot, the strip from its head.
        face.frame = NSRect(
            x: held == nil ? at.minX - frame.minX : 0, y: held == nil ? frame.minY - at.minY : 0,
            width: at.width, height: bounds.height
        )
    }

    /// Setting the whole frame skips `setFrameOrigin`: without this the glass
    /// kept showing the name of whoever stood there before.
    override var frame: NSRect {
        get { super.frame }
        set {
            super.frame = Self.aligned(newValue)
            pin()
        }
    }

    /// Between pixels each view inside rounded its own way, and the signs
    /// shook as the glass moved.
    private static func aligned(_ rect: NSRect) -> NSRect {
        NSRect(origin: aligned(rect.origin), size: rect.size)
    }

    private static func aligned(_ point: NSPoint) -> NSPoint {
        NSPoint(x: (point.x * 2).rounded() / 2, y: (point.y * 2).rounded() / 2)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(Self.aligned(origin))
        pin()
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.cornerRadius = pillRadius ?? bounds.height / 2
        } else {
            surface.layer?.cornerRadius = pillRadius ?? bounds.height / 2
            surface.layer?.cornerCurve = .continuous
            // The glass clips its content itself; this elder path needs
            // telling, or the face would float past the pill's edge.
            content.wantsLayer = true
            content.layer?.cornerRadius = pillRadius ?? bounds.height / 2
            content.layer?.cornerCurve = .continuous
            content.layer?.masksToBounds = true
        }
        pin()
    }

    // A plate nobody asked for clicks lets them by: the sidebar's lies under
    // the chosen row and ate its right click.
    override func rightMouseDown(with event: NSEvent) {
        guard let onRightClick else { return super.rightMouseDown(with: event) }
        onRightClick()
    }
}

/// What the glass holds: a press on it never drags the window.
private final class PlateContent: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What a strip of tabs gives its scroller: the row's geometry and the
/// melting halves. The spaces and the settings pages ride one scroller
/// (owner 2026-12-17).
@MainActor
protocol TabStrip: NSView {
    /// The strip's layer: the melt mask sits on it.
    var stripLayer: CALayer? { get }
    /// The glass's ground back over the melt; a `nil` mask hides it.
    func meltGlass(_ mask: CAGradientLayer?)
    /// Where the open tab stands, in the row's own coordinates.
    var openFrame: NSRect { get }
    /// Where the row's tail ends — the «+»'s place in the spaces.
    var addNaturalX: CGFloat { get }
    /// The sticky tail button's width; zero when the row has no tail.
    var tailButtonWidth: CGFloat { get }
    /// The melted edge the tail sticks at, in the row's coordinates.
    func stickAdd(at limit: CGFloat?)
    /// The open tab moved (animated) or the row was laid out anew.
    var onPlaced: ((NSRect?) -> Void)? { get set }
    /// The row's own height, without the scroller's spill.
    var rowHeight: CGFloat { get }
    /// The strip runs down a list instead of along a bar.
    var vertical: Bool { get }
}

extension TabStrip {
    var vertical: Bool { false }
}

/// The row of tabs, scrolling when it outgrows its room: it melts away under
/// the search and help buttons, and its one «+» sticks at the melted edge
/// while the row slides under it.
final class TabScroller: NSScrollView {
    let tabs: any TabStrip
    /// When pinned, the scroller keeps its own width (the board's titlebar);
    /// unpinned, the owner lays the frame by hand and tells the room (owner
    /// 2026-12-17: the settings' strip).
    private let pinned: Bool
    private let fade = CAGradientLayer()
    private var wide: NSLayoutConstraint?
    private var sideways: Bool?
    private var vertical: Bool { tabs.vertical }
    private var offset: CGFloat { vertical ? contentView.bounds.minY : contentView.bounds.minX }
    private var span: CGFloat { vertical ? bounds.height : bounds.width }
    private var docSpan: CGFloat { vertical ? tabs.frame.height : tabs.frame.width }
    /// Clear room round the row: the glass swells past its tab under the
    /// finger, and a scroll view cuts whatever leaves it.
    static let spill: CGFloat = 8
    /// The soft edge the row melts with, and the «+» stands beyond. The
    /// same road both ends take (owner 2026-12-16: the head's ramp must
    /// read like the tail's — «должен быть такой же как справа»); the
    /// head's zero stays at the road's edge — no offset on the left
    /// (owner 2026-12-16), the tail's stays where it is.
    private static let fadeLength: CGFloat = 48
    /// The tail's zero sits this far inside the road's edge (unchanged,
    /// owner 2026-12-16); the tail's depth counts the content past it.
    private static let tailInset: CGFloat = 12

    /// The most the row may take.
    var room: CGFloat = 80 {
        didSet { if room != oldValue { fit() } }
    }

    /// Room taken away at the head — the update badge stands there, and the
    /// row's end must not push into the search by the same step (owner
    /// 2026-12-15).
    var headroom: CGFloat = 0 {
        didSet { if headroom != oldValue { fit() } }
    }

    init(_ tabs: any TabStrip, pinned: Bool = true) {
        self.tabs = tabs
        self.pinned = pinned
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        verticalScrollElasticity = tabs.vertical ? .allowed : .none
        horizontalScrollElasticity = tabs.vertical ? .none : .allowed
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        // The road bleeds 8 pt past the row on both ends (owner 2026-12-16:
        // «-mx-8 px-8»): the row keeps 8 pt of air off the melted edge, and
        // the melt's room reaches 8 pt past it — the smear no longer stands
        // pressed to the edge. Top and bottom keep the glass's swell.
        contentInsets = NSEdgeInsets(top: Self.spill, left: Self.spill, bottom: Self.spill, right: Self.spill)
        let clip = LevelClip()
        clip.vertical = tabs.vertical
        contentView = clip
        contentView.drawsBackground = false
        documentView = tabs
        tabs.translatesAutoresizingMaskIntoConstraints = true
        translatesAutoresizingMaskIntoConstraints = !pinned && !tabs.vertical
        wantsLayer = true
        // Down a list the owner's constraints are the room.
        if !tabs.vertical {
            heightAnchor.constraint(equalToConstant: tabs.intrinsicContentSize.height + 2 * Self.spill).isActive = true
        }
        if pinned {
            wide = widthAnchor.constraint(equalToConstant: 200)
            wide?.isActive = true
        }
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView
        )
        tabs.onPlaced = { [weak self] open in
            self?.fit()
            if let open, let self { show(open) }
        }
        rememberedX = -Self.spill
        fit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func show(_ open: NSRect) {
        tabs.scrollToVisible(open.insetBy(dx: vertical ? 0 : -32, dy: vertical ? -32 : 0))
    }

    private func fit() {
        let most = max(80, room - headroom)
        var size = tabs.intrinsicContentSize
        if vertical { size.width = max(0, bounds.width - 2 * Self.spill) }
        tabs.setFrameSize(size)
        // The road fills its whole room (owner 2026-12-16) plus the 8 pt
        // bleed on every side (owner 2026-12-16: «-mx-8 px-8»): the melt
        // edge stands at the search whether or not the tabs reach it.
        wide?.constant = most + 2 * Self.spill
        stick()
        melt()
    }

    override func layout() {
        super.layout()
        if vertical { fit() }
        rest()
        stick()
        melt()
    }

    /// The melted edge the «+» sticks at, told to the row in the row's own
    /// coordinates (owner 2026-12-16). Sticky, one rule without exceptions:
    /// the button rides at the row's own end, clamps to the road's right
    /// edge only while its own place lies past that edge, and releases the
    /// moment its place comes back inside — pulled past an end, it rides
    /// back with the row (owner 2026-12-16).
    private func stick() {
        guard !vertical else { return }
        let raw = contentView.bounds.minX + bounds.width - Self.spill - tabs.tailButtonWidth
        tabs.stickAdd(at: min(tabs.addNaturalX, raw))
    }

    private var rested: CGFloat = 0
    /// Where the hand last left the row. A resize takes its measure from
    /// here, not from wherever the clamps dropped it: scrolled to the end,
    /// grown wide and squeezed back, the row comes home to that same end
    /// (owner 2026-12-15).
    private var rememberedX: CGFloat = 0

    /// At launch the row is scrolled while still a stub; given its width it
    /// stayed there, the first tab under the fade — the first layout starts
    /// it from its beginning, as far as the open tab needs. A width change
    /// later keeps the row where the hand left it.
    private func rest() {
        guard span != rested else { return }
        let first = rested == 0
        rested = span
        let end = max(-Self.spill, docSpan - span + Self.spill)
        let at = first ? -Self.spill : min(max(rememberedX, -Self.spill), end)
        contentView.scroll(to: vertical ? NSPoint(x: -Self.spill, y: at) : NSPoint(x: at, y: -Self.spill))
        reflectScrolledClipView(contentView)
        if first { show(tabs.openFrame) }
    }

    /// Every move of the row re-tells the sticky edge and re-melts the ends.
    @objc private func scrolled() {
        stick()
        melt()
    }

    /// The strip melts where it crosses the toolbar's edges; at the right
    /// edge one fade of the same length as the left one rides the road's
    /// edge, and the sticky «+» stands over it — the gradient lies beneath
    /// the button and nothing jumps when it sticks (owner 2026-12-16). The
    /// mask lives on the strip's own layer only: an ancestor mask around
    /// the glass breaks its Liquid Glass backdrop, so the pill keeps whole
    /// while the row melts under it (owner 2026-12-16). The «+» stands
    /// above the strip, past the mask: it sticks at the right edge while
    /// the row slides under it and melts before it. The mask's frame
    /// outlies the strip so nothing is cut hard at its top and bottom.
    /// Pulled past an end of an overflowing row, the row stays whole: it
    /// pulls away from the edge with air, and no mask eats into it
    /// (owner 2026-12-17 — the unravel read as a bug).
    private func melt() {
        // Along the strip, whichever way it runs.
        let docW = docSpan
        let over = docW - (span - 2 * Self.spill)
        let end = max(-Self.spill, docW - (span - 2 * Self.spill))
        let minX = offset
        let bLeft = max(0, -Self.spill - minX)
        let bRight = max(0, minX - end)
        let banding = bLeft > 0.5 || bRight > 0.5
        guard over > 0.5 || banding, span > 64, docW > 1 else {
            tabs.stripLayer?.mask = nil
            tabs.meltGlass(nil)
            return
        }
        let black = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        typealias Stops = [(x: CGFloat, ink: CGColor)]
        func rise(_ stops: inout Stops, _ x: CGFloat, _ color: CGColor, _ last: inout CGFloat) {
            if !stops.isEmpty, x <= last { stops[stops.count - 1].ink = color }
            else { stops.append((x, color)); last = x }
        }
        func fill(_ fade: CAGradientLayer, _ stops: Stops) {
            // The mask's frame outlies the strip so nothing is cut hard at
            // its top and bottom.
            let pad = tabs.rowHeight
            let lo = min(CGFloat(0), stops.first?.x ?? 0) - pad
            let hi = max(docW, stops.last?.x ?? docW) + pad
            fade.startPoint = vertical ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0, y: 0.5)
            fade.endPoint = vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 1, y: 0.5)
            fade.colors = stops.map { $0.ink }
            fade.locations = stops.map { NSNumber(value: Double(($0.x - lo) / (hi - lo))) }
            fade.frame = vertical
                ? CGRect(x: -pad, y: lo, width: tabs.bounds.width + 2 * pad, height: hi - lo)
                : CGRect(x: lo, y: -pad, width: hi - lo, height: tabs.bounds.height + 2 * pad)
        }
        // The left edge: the head has left the road, and the melt deepens
        // while the head is still close to it (owner 2026-12-16).
        var left = Stops(); var lastL: CGFloat = 0
        // A row that fits, pushed past its end, runs into the left edge too:
        // cut hard without the melt (owner 2026-12-20).
        if over > 0.5 || bRight > 0.5, bLeft <= 0.5 {
            // The head's zero rides the road's edge itself — no offset on
            // the left (owner 2026-12-16) — and the count starts from the
            // row's 8 pt of air: at rest the melt already spans it (owner
            // 2026-12-16: «в нуле уже 8pt»), and it deepens with the pull
            // up to the shared span.
            let depth = min(minX + 2 * Self.spill, Self.fadeLength)
            rise(&left, 0, clear, &lastL)
            rise(&left, minX, clear, &lastL)
            rise(&left, minX + depth, black, &lastL)
        } else {
            // Over the limit the row stays whole (owner 2026-12-17): the
            // banded end pulls away with air, no mask eats into it.
            rise(&left, 0, black, &lastL)
        }
        // The right edge: the melt lies left of the stuck «+», its zero a
        // few points under the button (owner 2026-12-16 chose «чуть под
        // кнопкой»), and it deepens as the tail slides under — the same
        // look as the left edge, coming and going without a jump when the
        // button sticks.
        let visRight = minX + span - Self.spill
        var rightStops = Stops()
        var lastRS: CGFloat = 0
        let crossing = docW - visRight
        if crossing > 0.5 {
            // The row crosses the road's edge exactly when the «+» sticks
            // (the row's width is the button's place plus its height), so
            // this branch is the stuck state; the zero sits 10 points
            // under the button and the depth grows with the crossing.
            let zero = visRight - Self.tailInset
            let depth = min(Self.fadeLength, crossing + Self.tailInset)
            rise(&rightStops, zero - depth, black, &lastRS)
            rise(&rightStops, zero, clear, &lastRS)
            rise(&rightStops, docW, clear, &lastRS)
        } else {
            // Over the limit the row stays whole (owner 2026-12-17): the
            // banded end pulls away with air, no mask eats into it.
            rise(&rightStops, docW, black, &lastRS)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var stops = left
        var lastS: CGFloat = lastL
        for (x, ink) in rightStops { rise(&stops, x, ink, &lastS) }
        fill(fade, Self.eased(stops))
        tabs.stripLayer?.mask = fade
        // The list stands on the sidebar's glass: there is no ground to lay
        // back over the plate.
        tabs.meltGlass(vertical ? nil : fade)
        CATransaction.commit()
    }

    /// The melt's fade follows the app's own eased law (owner 2026-12-16):
    /// the road of a critically damped spring settling from clear to ink,
    /// sampled at even fractions — the same shape every fade in the app
    /// takes.
    private static let easedRoad: [CGFloat] = {
        let law = Motion.normal.eased
        var state = MotionState(x: 0, v: 0)
        let dt = 1.0 / 240.0
        var road: [Double] = [0]
        var t = 0.0
        while t < Motion.Time.slower {
            law.step(&state, target: 1, dt: dt)
            t += dt
            road.append(state.x)
            if law.settled(state, target: 1) { break }
        }
        let count = 8
        var samples: [CGFloat] = []
        for i in 1...count {
            let at = t * Double(i) / Double(count + 1)
            let k = at / dt
            let lo = max(0, min(Int(k), road.count - 2))
            let mix = k - Double(lo)
            samples.append(CGFloat(max(0, min(1, road[lo] + (road[lo + 1] - road[lo]) * mix))))
        }
        return samples
    }()

    /// Every run between two differing inks is retold eased: the linear
    /// ramp is replaced by the eased road's samples (owner 2026-12-16).
    private static func eased(_ stops: [(x: CGFloat, ink: CGColor)]) -> [(x: CGFloat, ink: CGColor)] {
        guard stops.count > 1 else { return stops }
        var out: [(x: CGFloat, ink: CGColor)] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            out.append(a)
            let span = b.x - a.x
            guard span > 0.5, a.ink.alpha != b.ink.alpha else { continue }
            let parts = easedRoad.count + 1
            for (i, f) in easedRoad.enumerated() {
                let alpha = a.ink.alpha + (b.ink.alpha - a.ink.alpha) * f
                guard let ink = a.ink.copy(alpha: alpha) else { continue }
                out.append((a.x + span * CGFloat(i + 1) / CGFloat(parts), ink))
            }
        }
        out.append(stops[stops.count - 1])
        return out
    }

    /// A plain wheel turns the row too, by one axis chosen as it starts
    /// (owner 2026-12-14). The scrolling itself and the row's ends are the
    /// system's own now: a vertical hand is retold sideways, and the scroll
    /// view rubber-bands it natively (owner 2026-12-15).
    override func scrollWheel(with event: NSEvent) {
        if vertical {
            super.scrollWheel(with: event)
            if docSpan - (span - 2 * Self.spill) > 0.5 { rememberedX = offset }
            return
        }
        if event.phase.contains(.began) { sideways = nil }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let across = sideways ?? (abs(dx) >= abs(dy))
        if dx != 0 || dy != 0, !event.phase.isEmpty || !event.momentumPhase.isEmpty { sideways = across }
        if across {
            super.scrollWheel(with: event)
        } else if let told = retold(event) {
            super.scrollWheel(with: told)
        }
        // The hand's own doing, momentum and all: this is where the row was
        // left. The system's own shuffles during a resize never pass here,
        // so they cannot forge the memory (owner 2026-12-15).
        let over = tabs.frame.width - (bounds.width - 2 * Self.spill)
        if over > 0.5 { rememberedX = contentView.bounds.minX }
    }

    /// The same vertical gesture, told sideways: the scroll view reads it
    /// like a horizontal one, bands and all.
    private func retold(_ event: NSEvent) -> NSEvent? {
        let dy = event.scrollingDeltaY
        guard dy != 0, let cg = CGEvent(
            scrollWheelEvent2Source: nil,
            units: event.hasPreciseScrollingDeltas ? .pixel : .line,
            wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0
        ) else { return nil }
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(dy.rounded()))
        if event.hasPreciseScrollingDeltas {
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dy.rounded()))
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(event.phase.rawValue))
        // The momentum phase counts differently here: end is 3, not the 4
        // the NSEvent phase bits carry.
        let momentum: Int64
        if event.momentumPhase.contains(.ended) { momentum = 3 }
        else if event.momentumPhase.contains(.changed) { momentum = 2 }
        else if event.momentumPhase.contains(.began) { momentum = 1 }
        else { momentum = 0 }
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return NSEvent(cgEvent: cg)
    }
}

/// The row goes sideways only: it cannot be pulled up or down. The ends are
/// the system's own now — native banding runs past whatever a clip view
/// would clamp.
private final class LevelClip: NSClipView {
    var vertical = false

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        if vertical { rect.origin.x = -TabScroller.spill } else { rect.origin.y = -TabScroller.spill }
        return rect
    }
}

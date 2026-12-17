import AppKit
import CoreGraphics
import SwiftUI
import YattFFIBindings
import YattUI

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
    /// Each space's own colour, by id: the drop ring takes it from here.
    private var colors: [String: UInt8] = [:]
    private var dropdown: GlassMenu?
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        // The glass stands beside the strip, never inside a layer the melt
        // masks: an ancestor mask breaks its Liquid Glass backdrop.
        addSubview(plate)
        plate.wantsLayer = true
        strip.wantsLayer = true
        addSubview(glassMelt)
        addSubview(strip)
        // The «+» stands above the strip, past the melt's mask: it sticks
        // at the right edge and never melts (owner 2026-12-16).
        addSubview(addButton)
        // A layer of its own keeps it over the melt's.
        addButton.wantsLayer = true
        // Same as the dots button: the default "Button" would come out if
        // the image ever stops drawing.
        addButton.title = ""
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Новый спейс")
        addButton.isBordered = false
        addButton.contentTintColor = Palette.textSecondary
        addButton.toolTip = "Новый спейс"
        addButton.target = self
        addButton.action = #selector(add)
        addButton.alphaValue = 0
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: fullWidth, height: Self.height)
    }

    /// The row's own width, the «+» counted in: there is one «+», and it
    /// belongs to the row (owner 2026-12-15).
    var fullWidth: CGFloat { tabs.reduce(0) { $0 + $1.face.width + Self.gap } + Self.height }

    /// The scroller rides any strip that gives it these (owner 2026-12-17).
    var rowHeight: CGFloat { Self.height }
    var tailButtonWidth: CGFloat { Self.height }

    /// Where the «+» would stand at the row's end.
    var addNaturalX: CGFloat { tabs.reduce(0) { $0 + $1.face.width + Self.gap } }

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

    private var shown: [SpaceInfo] = []
    private var clock: (space: String, look: PlateTimer)?

    /// What runs in a space, shown on its plate.
    func timer(_ look: PlateTimer?, on space: String?) {
        clock = look.flatMap { look in space.map { (space: $0, look: look) } }
        for tab in tabs {
            let own = tab.id == clock?.space ? clock?.look : nil
            tab.face.timer(own)
        }
    }
    private var note: (text: String, space: String)?

    /// The running time beside another space's name.
    func note(_ text: String?, on space: String?) {
        let new = text.flatMap { text in space.map { (text: text, space: $0) } }
        guard new?.text != note?.text || new?.space != note?.space else { return }
        note = new
        show(shown, current: current)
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
    }

    /// The count is over: the ring becomes a ticked box and goes, then the space.
    private func settle(_ id: String, _ finish: @escaping @MainActor () -> Void) {
        let quick = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !quick { faces(of: id).forEach { $0.tickOff() } }
        let timer = Timer(timeInterval: quick ? 0.05 : 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.doomed[id] = nil
                finish()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        doomed[id] = (timer, Date())
    }

    func revive(_ id: String) {
        guard let doom = doomed.removeValue(forKey: id) else { return }
        doom.timer.invalidate()
        faces(of: id).forEach { $0.revive() }
    }

    static let agentAt = Notification.Name("yatt.agentAt")
    /// A call came back wrong: the tab's dots wiggle.
    static let agentFailedAt = Notification.Name("yatt.agentFailedAt")
    private var thinking: [String: Timer] = [:]

    /// An agent's call came back wrong: the space's dots wiggle once.
    @objc private func agentFailed(_ note: Notification) {
        guard let id = note.object as? String, window != nil else { return }
        faces(of: id).forEach { $0.agentError() }
    }

    /// An agent touched a space: its tab thinks until the calls stop.
    @objc private func agent(_ note: Notification) {
        guard let id = note.object as? String, window != nil else { return }
        if thinking[id] == nil { faces(of: id).forEach { $0.think(true) } }
        thinking[id]?.invalidate()
        let timer = Timer(timeInterval: 8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thinking[id] = nil
                self?.faces(of: id).forEach { $0.think(false) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        thinking[id] = timer
    }

    private func faces(of id: String) -> [TabFace] {
        tabs.first { $0.id == id }.map { [$0.face] } ?? []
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
        if tabs.map(\.id) != spaces.map(\.id) {
            if window != nil, tabs.contains(where: { tab in !spaces.contains { $0.id == tab.id } }) {
                for tab in tabs { was[tab.id] = tab.button.frame.minX }
                plateWas = plate.frame.minX
                addWas = addButton.frame.minX
            }
            let known = Set(tabs.map(\.id))
            born = known.isEmpty ? nil : spaces.map(\.id).first { !known.contains($0) }
            rebuild(spaces)
        }
        for (index, space) in spaces.enumerated() {
            let tab = tabs[index]
            let name = note?.space == space.id && space.id != current
                ? "\(space.name) · \(note?.text ?? "")" : space.name
            tab.face.show(name, space.id == current ? Palette.textPrimary : Palette.textSecondary)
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
            was[tab.id].map { (tab.button, $0 - tab.button.frame.minX) }
        }
        moves.append((addButton, addWas - addButton.frame.minX))
        if !Glide.isMoving(plate) { moves.append((plate, plateWas - plate.frame.minX)) }
        for (view, travel) in moves where abs(travel) > 0.5 {
            view.wantsLayer = true
            let slide = CASpringAnimation(perceptualDuration: 0.35, bounce: 0)
            slide.keyPath = "transform.translation.x"
            slide.fromValue = travel
            slide.toValue = 0
            slide.duration = slide.settlingDuration
            view.layer?.add(slide, forKey: "close")
        }
    }

    private func rebuild(_ spaces: [SpaceInfo]) {
        dropdown?.close()
        colors = [:]
        tabs.forEach { $0.button.removeFromSuperview() }
        hovered = nil
        tabs = spaces.enumerated().map { index, space in
            let button = TabButton(title: "", target: self, action: #selector(select(_:)))
            button.isBordered = false
            button.tag = index
            if index < 9 { button.toolTip = "⌘\(index + 1)" }
            button.onRightClick = { [weak self] in self?.popUp(space.id) }
            button.onPress = { [weak self] event in self?.press(space.id, event) }
            button.onDrag = { [weak self] event in self?.drag(event) }
            button.onRelease = { [weak self] in self?.release() ?? false }
            let face = TabFace()
            face.onMore = { [weak self] in self?.popUp(space.id) }
            button.addSubview(face)
            strip.addSubview(button)
            return (space.id, button, face)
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
        timer(clock?.look, on: clock?.space)
        for (id, doom) in doomed {
            faces(of: id).forEach { $0.doom(for: max(0, doom.end.timeIntervalSinceNow), of: Self.grace) }
        }
    }

    /// Another space's tab under the point, with its frame in the window.
    func tab(at point: NSPoint) -> (id: String, frame: NSRect)? {
        let local = convert(point, from: nil)
        guard let tab = tabs.first(where: { $0.id != current && $0.button.frame.contains(local) })
        else { return nil }
        return (tab.id, convert(tab.button.frame, to: nil))
    }

    /// Marks the tab a dragged task would be dropped on: a ring in the
    /// hovered space's own colour (owner 2026-12-17).
    func highlight(_ id: String?) {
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
        var x: CGFloat = 0
        for tab in tabs {
            let width = tab.face.width
            tab.button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
            // The open tab's face is pinned by the glass, not by the button.
            if tab.face !== plate.hosted { tab.face.frame = tab.button.bounds }
            x += width + Self.gap
        }
        // The «+» sticks at the melted edge; nil is not told here — the
        // scroller's stick() runs on every scroll and resize (owner
        // 2026-12-15).
        addButton.frame = NSRect(x: addLimit ?? addNaturalX, y: 0, width: Self.height, height: Self.height)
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
        addButton.contentTintColor = Palette.textSecondary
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
        if window != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(agent(_:)), name: Self.agentAt, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(agentFailed(_:)), name: Self.agentFailedAt, object: nil)
        }
        super.viewDidMoveToWindow()
        watchClicks()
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
    /// Which landing the pending tidy-up belongs to.
    private var landing = 0
    private var clicks: Any?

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
        guard doomed[id] == nil, let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        // Its own place, wherever it happens to be flying just now.
        let home = tabs.prefix(from).reduce(0) { $0 + $1.face.width + Self.gap }
        pull = Pull(
            id: id, start: convert(event.locationInWindow, from: nil).x,
            home: home, to: from
        )
        // The glass swells under the hand, and what the open tab says swells
        // with it: its face goes inside for as long as the press lasts.
        if id == current { setOpenFaceInGlass(true) }
    }

    private func drag(_ event: NSEvent) {
        guard var now = pull, tabs.count > 1,
              let from = tabs.firstIndex(where: { $0.id == now.id }) else { return }
        let travel = convert(event.locationInWindow, from: nil).x - now.start
        if !now.moving {
            guard abs(travel) > 4 else { return }
            now.moving = true
            pull = now
            lifted = now.id
            // A landing still under way is over: this carry takes it from here.
            landing += 1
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
        let width = button.frame.width
        let total = tabs.reduce(0) { $0 + $1.face.width + Self.gap }
        // On half points: between pixels the plate's sign and its ground
        // rounded each its own way, and the sign shook.
        let x = (min(max(now.home + travel, 0), total - width - Self.gap) * 2).rounded() / 2
        // Under the hand there is no spring: tab and glass stay on it.
        Glide.hold(button, x: x, width: width)
        if now.id == current { Glide.hold(plate, x: x, width: width) }
        // Its place: past the middles of the tabs before it.
        var edge: CGFloat = 0
        var place = 0
        for (index, tab) in tabs.enumerated() where index != from {
            if x + width / 2 > edge + width / 2 + tab.face.width / 2 { place += 1 }
            edge += tab.face.width + Self.gap
        }
        if place != now.to {
            now.to = place
            settle(from: from, to: place, held: true)
        }
        pull = now
        button.autoscroll(with: event)
    }

    /// True when the press had turned into a drag.
    private func release() -> Bool {
        guard let now = pull else { return false }
        pull = nil
        guard now.moving, let from = tabs.firstIndex(where: { $0.id == now.id }) else {
            // Back into the button once the glass has settled.
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.Time.normal) { [weak self] in
                guard let self, pull == nil, lifted == nil else { return }
                setOpenFaceInGlass(false)
            }
            return false
        }
        settle(from: from, to: now.to, held: false)
        // The views keep their places in the new order, nothing is rebuilt.
        tabs.insert(tabs.remove(at: from), at: now.to)
        for (index, tab) in tabs.enumerated() {
            tab.button.tag = index
            tab.button.toolTip = index < 9 ? "⌘\(index + 1)" : nil
        }
        // The face's place moves with the new order; it rides its glass
        // until both have landed.
        var x: CGFloat = 0
        plate.place(tabs.map { tab in
            defer { x += tab.face.width + Self.gap }
            return NSRect(x: x, y: 0, width: tab.face.width, height: Self.height)
        })
        plate.held = tabs.firstIndex { $0.id == current }
        // Kept at once: a carry begun before the landing must find this order.
        if now.to != from { onMove?(now.id, now.to) }
        landing += 1
        let this = landing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, this == landing else { return }
            addSubview(plate, positioned: .below, relativeTo: glassMelt)
            plateOver = false
            setOpenFaceInGlass(false)
            lifted = nil
            needsLayout = true
        }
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
            let covered = carried.map { $0.intersection(tab.button.frame).width } ?? 0
            let hold = veil * min(max(covered / Self.melt, 0), 1)
            guard !over, hold > 0.01, tab.id != veiled, let carried, let layer = view.layer else {
                view.layer?.mask = nil
                continue
            }
            let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
            // Over the whole row, not just the visible width: the strip
            // scrolls, and a mask pinned to the first screenful shows its
            // edge on a tab carried to the right (owner 2026-12-17).
            let wide = max(
                strip.bounds.width,
                tabs.reduce(0) { $0 + $1.face.width + Self.gap },
                1
            )
            let at = tab.button.frame.minX
            mask.frame = CGRect(x: -at, y: -8, width: wide, height: tab.button.frame.height + 16)
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            func alpha(_ a: CGFloat) -> CGColor { CGColor(gray: 0, alpha: 1 - hold * (1 - a)) }
            // Eased, not straight: no line where the fade begins or ends.
            let steps: [(CGFloat, CGFloat)] = [(1, 1), (0.75, 0.85), (0.5, 0.5), (0.25, 0.15), (0, 0)]
            var colors: [CGColor] = [], places: [NSNumber] = []
            for (far, a) in steps {
                colors.append(alpha(a))
                places.append(NSNumber(value: Double(min(max((carried.minX - far * Self.melt) / wide, 0), 1))))
            }
            for (far, a) in steps.reversed() {
                colors.append(alpha(a))
                places.append(NSNumber(value: Double(min(max((carried.maxX + far * Self.melt) / wide, 0), 1))))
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
        var order = Array(tabs.indices)
        order.remove(at: from)
        order.insert(from, at: to)
        var x: CGFloat = 0
        for index in order {
            let tab = tabs[index]
            if index != from || !held {
                // Coming to rest is softer than making way.
                let spring = held ? Motion.faster.bouncy1 : Motion.normal.eased
                Glide.span(tab.button, x: x, width: tab.face.width, spring: spring)
                if tab.id == current { Glide.span(plate, x: x, width: tab.face.width, spring: spring) }
            }
            x += tab.face.width + Self.gap
        }
    }

    private func hover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        addButton.contentTintColor = addButton.frame.contains(point) ? Palette.textPrimary : Palette.textSecondary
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
        var x: CGFloat = 0
        for tab in tabs {
            if tab.id == current { return NSRect(x: x, y: 0, width: tab.face.width, height: Self.height) }
            x += tab.face.width + Self.gap
        }
        return .zero
    }

    private func place(animated: Bool) {
        var x: CGFloat = 0
        var spots: [NSRect] = []
        for tab in tabs {
            let frame = NSRect(x: x, y: 0, width: tab.face.width, height: Self.height)
            spots.append(frame)
            x += frame.width + Self.gap
        }
        plate.place(spots)
        setOpenFaceInGlass(plateOver)
        guard lifted == nil, let open = tabs.firstIndex(where: { $0.id == current }) else { return }
        let frame = spots[open]
        onPlaced?(animated ? frame : nil)
        // Under a new space the glass doesn't travel: it pops with the tab.
        if animated, window != nil, current != born {
            Glide.span(plate, x: frame.minX, width: frame.width, spring: Motion.fast.eased)
        } else if current == born || !Glide.isMoving(plate) {
            plate.frame = frame
        }
    }

    /// True while the glass rides over the strip: a tab is carried.
    private var plateOver = false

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
        var moves: [(NSView, CGFloat)] = [(tab.button, -28), (addButton, -tab.button.frame.width)]
        if id == current { moves.append((plate, -28)) }
        for (view, travel) in moves {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let law = Motion.normal.eased
            let slide = CASpringAnimation(keyPath: "transform.translation.x")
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
        if dropdown?.isOpen == true {
            dropdown?.close()
            return
        }
        guard doomed[id] == nil, let tab = tabs.first(where: { $0.id == id }) else { return }
        var rows = [TabMenu.Row(symbol: "pencil", title: "Переименовать", role: .plain) {
            [weak self] in self?.onRename?(id)
        }]
        if tabs.count - doomed.count > 1 {
            rows.append(TabMenu.Row(symbol: "trash", title: "Удалить", role: .destructive) {
                [weak self] in self?.onDelete?(id)
            })
        }
        let color = shown.first { $0.id == id }?.color ?? 0
        let content = TabMenu(rows, color: color, tryColor: { [weak self] tried in
            // Put on for a look; none takes the space's own back.
            guard let self, let own = shown.first(where: { $0.id == id })?.color else { return }
            faces(of: id).forEach { $0.tintPlate(tried ?? own) }
        }, pick: { [weak self] number in
            guard let self else { return }
            self.onColor?(id, number)
            // A pick lands: the plate is tossed (owner 2026-12-15).
            self.faces(of: id).forEach { $0.toss() }
        }, icon: (
            current: SpaceIcons.of(id),
            preview: { [weak self] name in
                self?.faces(of: id).forEach { $0.plateIcon(name) }
            },
            pick: { [weak self] name in
                SpaceIcons.set(name, for: id)
                self?.faces(of: id).forEach { $0.plateIcon(name) }
            },
            chosen: { [weak self] in
                // An icon pick lands: the plate pops and the sign bounces
                // with it, as the space disc (owner 2026-12-15).
                self?.faces(of: id).forEach { $0.toss(iconBounces: true) }
            }
        )) {
            [weak self] in self?.dropdown?.close()
        }
        let opened = GlassMenu(content: content, width: content.frame.width, height: content.frame.height)
        dropdown = opened
        opened.toggle(anchor: tab.button)
    }

    @objc private func select(_ sender: NSButton) {
        // A carry lands on its own mouseUp and never reaches here; a click
        // that does reach here must open the tab even while the previous
        // carry is still settling.
        guard tabs.indices.contains(sender.tag) else { return }
        let id = tabs[sender.tag].id
        // A click on a tab on its way out only takes that back.
        if doomed[id] != nil { return revive(id) }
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
    private static let height: CGFloat = 30
    private static let badgeSize = NSSize(width: 21, height: 17)
    private static let spacing: CGFloat = 6
    private static let trailing: CGFloat = 8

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
            Glide.alpha(more, to: (isHovered || thinkingAgent) && !isDoomed ? 1 : 0, law: Motion.faster.eased)
            tint()
            needsLayout = true
        }
    }

    private var fullWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 4 }
    /// A long name stops here and melts away; the whole of it is in «Переименовать».
    private var textWidth: CGFloat { min(fullWidth, 150) }
    /// Short names don't make stubs.
    private static let minWidth: CGFloat = 120

    var width: CGFloat {
        max(Self.minWidth, Self.leading + Self.badgeSize.width + Self.spacing + textWidth + Self.trailing)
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
            shape.position = CGPoint(x: Self.leading + Self.badgeSize.width / 2, y: Self.height / 2)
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
        square.duration = 0.25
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
        draw.beginTime = CACurrentMediaTime() + 0.2
        draw.duration = 0.2
        draw.fillMode = .backwards
        tick.add(draw, forKey: "draw")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + 0.55
        fade.duration = 0.25
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        shape.add(fade, forKey: "fade")
    }

    /// The agent is at work in this space: the «⋯» stands out without hover.
    private(set) var thinkingAgent = false

    /// An agent is at work in this space: the «⋯» draws itself on and keeps
    /// bouncing, the space's sign pulses and a gleam crosses the name now
    /// and then.
    func think(_ on: Bool) {
        layer?.mask = nil
        thinkingAgent = on
        badge.pulses = on
        if on {
            more.agentWork(true)
            Glide.alpha(more, to: 1, law: Motion.faster.eased)
        } else {
            // The drawOff plays out while the button still stands.
            more.agentWork(false)
            Glide.alpha(more, to: isHovered && !isDoomed ? 1 : 0, law: Motion.faster.eased)
        }
        needsLayout = true
        guard on else { return }
        wantsLayer = true
        layoutSubtreeIfNeeded()
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !calm, bounds.width > 0 else { return }
        // Three tabs wide, so it is solid wherever the gleam is not.
        let wide = bounds.width * 3, half = 26 / wide
        let gleam = CAGradientLayer()
        gleam.bounds = CGRect(x: 0, y: 0, width: wide, height: bounds.height)
        gleam.position = CGPoint(x: -40, y: bounds.midY)
        gleam.startPoint = CGPoint(x: 0, y: 0.5)
        gleam.endPoint = CGPoint(x: 1, y: 0.5)
        let solid = NSColor.black.cgColor, thin = NSColor.black.withAlphaComponent(0.3).cgColor
        gleam.colors = [solid, solid, thin, solid, solid]
        gleam.locations = [0, 0.5 - half, 0.5, 0.5 + half, 1].map { NSNumber(value: Double($0)) }
        // A quick pass, then a rest.
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = -40
        run.toValue = bounds.width + 40
        run.duration = 0.65
        run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let rest = CAAnimationGroup()
        rest.animations = [run]
        rest.duration = 2.4
        rest.repeatCount = .infinity
        gleam.add(rest, forKey: "gleam")
        layer?.mask = gleam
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
        if isHovered { Glide.alpha(more, to: 1, law: Motion.faster.eased) }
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
        badge.alphaValue = on ? 1 : 0.9
    }

    /// Slides in from the right edge to end just short of the button's
    /// middle; longer than Rex's 22 pt (owner 2026-12-13).
    private static let fadeLength: CGFloat = 32
    private static let glide: CFTimeInterval = Motion.Time.fast

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        badge.frame = NSRect(
            x: Self.leading, y: (bounds.height - Self.badgeSize.height) / 2,
            width: Self.badgeSize.width, height: Self.badgeSize.height
        )
        label.frame = NSRect(
            x: badge.frame.maxX + Self.spacing - 2, y: (bounds.height - height) / 2 + 1,
            width: textWidth, height: height
        )
        // Concentric with the tab's round end.
        let side: CGFloat = 22
        let inset = (bounds.height - side) / 2
        more.frame = NSRect(x: bounds.width - inset - side, y: inset, width: side, height: side)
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
        let end = (isHovered || thinkingAgent) && textWidth > room + 2 ? room : fullWidth > textWidth ? textWidth : wide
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

    /// Only the dots take clicks, and only while they show.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // The dots take a click only while the pointer is really on them:
        // the hover flag alone can lag behind a row scrolled under a still
        // hand, and then an invisible «⋯» would steal the tab's click.
        guard isHovered, !isDoomed, hit === more, let window else { return nil }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return more.frame.contains(pointer) ? hit : nil
    }

    /// The dots show and the point of the window is on them.
    func isOnDots(_ point: NSPoint) -> Bool {
        isHovered && !isDoomed && more.frame.contains(convert(point, from: nil))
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
    /// Bumped when an icon pick lands; the bump drives the system bounce.
    @Published var bounce = 0
}

private struct BadgeSignView: View {
    @ObservedObject var sign: BadgeSign

    var body: some View {
        // The glyph sits in its own box, centred by hand (`SpaceIcons.box`),
        // and walks by the ink's mass onto the plate's middle.
        let box = SpaceIcons.box(of: sign.symbol, size: 8.5, weight: .semibold)
        let shift = SpaceIcons.opticalOffset(sign.symbol, size: 8.5, weight: .semibold)
        Image(systemName: sign.symbol)
            .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: sign.bounce)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: box.width, height: box.height)
            .offset(shift)
            .frame(maxWidth: .infinity, maxHeight: .infinity) // dead centre of the plate
            // The sign fades over (owner 2026-12-15): no swap queue, the
            // last change wins at once, however fast the mouse travels.
            // Flattened first: fading under the plate's blend made it
            // blink, as `SwapIcon` says.
            .compositingGroup()
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: Motion.Time.fast), value: sign.symbol)
    }
}

/// The plate the board's miniature will sit in (the owner draws the icon),
/// measured off the owner's 2x screenshot of Rex (2026-12-13), in four parts:
/// a 0.5 pt ring of shade outside, a flat bluish face 20×16, a radial glow
/// hanging from the top edge's middle (twice as wide as tall), and a 0.5 pt
/// rim 0.5 pt inside the face, brightest along the top.
private final class BadgeView: NSView {
    private static let radius: CGFloat = 6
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

    var pulses = false {
        didSet {
            guard pulses != oldValue, let host = subviews.first else { return }
            host.wantsLayer = true
            guard pulses else {
                host.layer?.removeAnimation(forKey: "pulse")
                return
            }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            host.layer?.add(pulse, forKey: "pulse")
        }
    }

    var icon = SpaceIcons.standard {
        didSet {
            guard icon != oldValue else { return }
            showGlyph()
        }
    }

    var timer: PlateTimer? {
        didSet {
            guard timer != oldValue else { return }
            showGlyph()
            needsDisplay = true
        }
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

    /// Room for the sign to shrink and grow, about the face's middle; the
    /// sign sits half a point high — padding bottom 0.5 (owner 2026-12-15).
    override func layout() {
        super.layout()
        subviews.first?.frame = bounds.insetBy(dx: -4, dy: -4).offsetBy(dx: 0, dy: 0.5)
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
            context.addPath(TaskImages.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), Self.radius).cgPath)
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
            let radius = Self.radius + 0.5 - inset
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
private final class DotsButton: NSButton {
    private let round = HoverFill(alpha: 0.06)
    /// Whether the mouse is over the dots: the icon's tint is labelColor on
    /// hover, secondaryLabelColor without (owner 2026-12-13).
    private var hovered = false {
        didSet {
            tint()
        }
    }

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
        toolTip = "Действия"
        addSubview(round, positioned: .below, relativeTo: nil)
        addSubview(symbol)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    /// The dots, drawn by an image view: NSButton itself takes no symbol
    /// effects. DrawOn when the agent starts, bounce while it works,
    /// drawOff when it ends, wiggle on an error (owner 2026-12-17).
    private let symbol = NSImageView()

    /// The agent is at work in this space.
    func agentWork(_ on: Bool) {
        symbol.removeAllSymbolEffects()
        working = on
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, symbol.image != nil else { return }
        if on {
            symbol.addSymbolEffect(.drawOn)
            // The dots light up one by one, the rest dimmed (owner 2026-12-17).
            symbol.addSymbolEffect(
                .variableColor.iterative.dimInactiveLayers,
                options: .repeat(.periodic(nil, delay: 0.4))
            )
        } else {
            symbol.addSymbolEffect(.drawOff)
            // The draw-off leaves the dots hidden; once it has played, clear
            // the effect so a later hover shows them again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.working else { return }
                self.symbol.removeAllSymbolEffects()
            }
        }
    }

    /// A call came back wrong: a wiggle, once, the work goes on.
    func agentError() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, symbol.image != nil else { return }
        symbol.addSymbolEffect(.wiggle.clockwise, options: .repeat(.periodic(1)))
    }

    private var working = false

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        round.frame = bounds
        symbol.frame = bounds
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        round.show(true)
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        round.show(false)
    }

    /// The icon's tint: secondaryLabelColor without hover, labelColor on hover.
    private func tint() {
        contentTintColor = hovered ? Palette.textPrimary : NSColor.secondaryLabelColor
        symbol.contentTintColor = contentTintColor
    }

    /// The ellipsis at bold weight; the point size is the image's current one.
    private static func dotsImage() -> NSImage? {
        guard let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Действия") else { return nil }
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
    /// The circles with the same 10 pt over and under them.
    private static let paletteRow: CGFloat = 36
    private static let rule: CGFloat = 1
    private let shut: () -> Void
    private let tryColor: (UInt8?) -> Void
    private var restore: () -> Void = {}
    private var picked: UInt8 = 0
    private var swatches: [Swatch] = []
    /// The held return to the space's own colour, cancelled when another
    /// swatch takes the pointer.
    private var revert: DispatchWorkItem?

    init(
        _ rows: [Row], color: UInt8, tryColor: @escaping (UInt8?) -> Void = { _ in },
        pick: @escaping (UInt8) -> Void,
        icon: (current: String, preview: (String) -> Void, pick: (String) -> Void, chosen: () -> Void),
        shut: @escaping () -> Void
    ) {
        self.shut = shut
        self.tryColor = tryColor
        var tried = icon.current
        restore = { icon.preview(tried) }
        let grid = IconGrid(
            SpaceIcons.all, current: icon.current,
            // The preview only paints the plate; a hover is not a pick, it
            // keeps its hands off what is kept (owner 2026-12-15).
            preview: { icon.preview($0 ?? tried) },
            pick: {
                tried = $0
                icon.pick($0)
                // A real pick, not the hover preview: only here the plate
                // is tossed (owner 2026-12-15).
                icon.chosen()
                shut()
            }
        )
        let size = NSSize(
            width: grid.frame.width,
            height: grid.frame.height + CGFloat(rows.count) * Self.row + Self.paletteRow + 2 * Self.rule
                + 2 * Self.inset
        )
        super.init(frame: NSRect(origin: .zero, size: size))
        // The icons first, then the colours, then what else can be done.
        let top = grid.frame.height
        addSubview(grid)
        grid.tint = SpacePalette.color(color) ?? .systemGray
        // The colours stand between two lines, edge to edge.
        for y in [top, top + Self.rule + Self.paletteRow] {
            let line = NSBox(frame: NSRect(x: 0, y: y, width: size.width, height: Self.rule))
            line.boxType = .separator
            addSubview(line)
        }
        for (index, row) in rows.enumerated() {
            let view = TabMenuRow(row) { [weak self] in
                self?.shut()
                row.action()
            }
            view.frame = NSRect(
                x: Self.inset, y: top + 2 * Self.rule + Self.paletteRow + Self.inset + CGFloat(index) * Self.row,
                width: size.width - 2 * Self.inset, height: Self.row
            )
            addSubview(view)
        }
        // The palette stands over the rows, and stays open while one tries.
        picked = color
        let count = UInt8(SpacePalette.count)
        // As wide as the tab's «⋯» button, on the column the icons stand in.
        let side: CGFloat = 22
        let left = Self.inset + TabMenuRow.lead
        let step = (size.width - 2 * left - side) / CGFloat(count - 1)
        for number in 0..<count {
            let swatch = Swatch(number) { [weak self, weak grid] in
                self?.revert?.cancel()
                self?.revert = nil
                grid?.tint = SpacePalette.color(number) ?? .systemGray
                self?.swatches.forEach { $0.chosen = $0.number == number }
                self?.picked = number
                pick(number)
            }
            swatch.onHover = { [weak self, weak grid] inside in
                guard let self else { return }
                if inside {
                    // Another swatch took the pointer: the return is off.
                    self.revert?.cancel()
                    self.revert = nil
                    grid?.tint = SpacePalette.color(number) ?? .systemGray
                    self.tryColor(number)
                } else {
                    // Crossing a gap lands on the next swatch before this
                    // runs, so the own colour never flashes through
                    // (owner 2026-12-15).
                    let step = DispatchWorkItem { [weak self, weak grid] in
                        guard let self else { return }
                        grid?.tint = SpacePalette.color(self.picked) ?? .systemGray
                        self.tryColor(nil)
                    }
                    self.revert = step
                    DispatchQueue.main.asyncAfter(deadline: .now() + Motion.Time.faster, execute: step)
                }
            }
            swatch.frame = NSRect(
                x: left + CGFloat(number) * step, y: top + Self.rule + (Self.paletteRow - side) / 2,
                width: side, height: side
            )
            // Half a step over the gaps, the whole band over and under.
            swatch.pad = NSSize(width: max(0, (step - side) / 2), height: (Self.paletteRow - side) / 2)
            swatch.chosen = number == color
            swatches.append(swatch)
            addSubview(swatch)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shut with the pointer still on a try: the space's own comes back.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window == nil, self.window != nil else { return }
        revert?.cancel()
        revert = nil
        tryColor(nil)
        restore()
    }

    override var isFlipped: Bool { true }
}

/// The sign on a space's plate, kept by the space's id.
enum SpaceIcons {
    static let key = "yatt.spaceIcons"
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

    /// The shift that puts the glyph's ink mass on the container's centre
    /// (owner 2026-12-17: every icon centred, by one rule, no hand moves).
    /// Renders the glyph once, weighs the ink by alpha and returns how far
    /// the box's centre sits from the ink's centroid: x right+, y down+
    /// (SwiftUI). Cached: the set of icons is fixed.
    static func opticalOffset(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGSize {
        let id = "\(name)|\(size)|\(weight.rawValue)"
        if let hit = opticalOffsets[id] { return hit }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let image = base.withSymbolConfiguration(.init(pointSize: size, weight: weight))
        else { return .zero }
        // Eight times over: the shift lands on an eighth of a point. The
        // bitmap context is 1 pt = 1 px, so the glyph is drawn scaled by
        // the same factor the canvas is, and the sums divide back down.
        let scale: CGFloat = 8
        let box = image.size
        let wide = Int((box.width * scale).rounded(.up))
        let high = Int((box.height * scale).rounded(.up))
        guard wide > 0, high > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ),
              let bytes = rep.bitmapData,
              let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return .zero }
        context.imageInterpolation = NSImageInterpolation.high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: box.width * scale, height: box.height * scale))
        NSGraphicsContext.restoreGraphicsState()
        // The rep's rows read from the top; the ink is weighed by alpha,
        // so a chimney counts as much as the eye gives it.
        var massX: CGFloat = 0, massY: CGFloat = 0, mass: CGFloat = 0
        let stride = rep.bytesPerRow
        for y in 0..<high {
            let row = bytes + y * stride
            for x in 0..<wide {
                let a = CGFloat(row[x * 4 + 3])
                guard a > 0 else { continue }
                massX += CGFloat(x) * a; massY += CGFloat(y) * a; mass += a
            }
        }
        guard mass > 0 else { return .zero }
        let inkX = massX / mass / scale
        let inkTopY = massY / mass / scale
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
    static let key = "yatt.spaceAccentOn"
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
    static let names = ["Серый", "Синий", "Зелёный", "Оранжевый", "Красный", "Фиолетовый"]
}

private final class Swatch: NSView {
    let number: UInt8
    var onHover: ((Bool) -> Void)?
    var chosen = false {
        didSet {
            guard chosen != oldValue else { return }
            if window != nil {
                let fade = CATransition()
                fade.duration = Motion.Time.fast
                wantsLayer = true
                layer?.add(fade, forKey: "chosen")
            }
            needsDisplay = true
        }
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
                fade.duration = Motion.Time.fast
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
        NSBezierPath(ovalIn: chosen ? bounds.insetBy(dx: 3.5, dy: 3.5) : bounds).fill()
        guard chosen else { return }
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
        ring.lineWidth = 1.5
        Palette.textPrimary.setStroke()
        ring.stroke()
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

private final class TabMenuRow: NSView {
    /// Where the icon's 22 slot (16 and 3 around) starts in the row.
    static let lead: CGFloat = 6
    private let fill = HoverFill(alpha: 0.055)
    private let action: () -> Void

    init(_ row: TabMenu.Row, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 172, height: 30))
        let color: NSColor = row.role == .destructive ? .systemRed : Palette.textPrimary
        fill.frame = bounds
        // The row is widened to the menu after this.
        fill.autoresizingMask = [.width, .height]
        fill.radius = GlassMenu.radius - 6
        addSubview(fill)
        let icon = NSImageView(frame: NSRect(x: Self.lead + 3, y: 7, width: 16, height: 16))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        addSubview(icon)
        let title = NSTextField(labelWithString: row.title)
        title.font = .systemFont(ofSize: 13)
        title.textColor = color
        title.frame = NSRect(x: Self.lead + 23, y: 6, width: 135, height: 17)
        addSubview(title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(row.title)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { fill.show(true, fading: false) }
    override func mouseExited(with event: NSEvent) { fill.show(false, fading: false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // The open tab's every view lies over the glass and took its press,
        // so the glass never answered: whatever the point lands on — the
        // face, the icon's hosting view, the name — let it through (the
        // plate opens the menu for a press on the dots).
        var view = hit
        while let next = view, !(next is TabButton) { view = next.superview }
        guard let button = view as? TabButton else { return hit === self ? nil : hit }
        if button.isCurrent { return nil }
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
            glass.style = .regular
            glass.contentView = content
            // The pill's glass is a background for the open tab's controls,
            // like the header's glass buttons: it is interactive.
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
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
        face.frame = NSRect(
            x: held == nil ? at.minX - frame.minX : 0, y: 0, width: at.width, height: bounds.height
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

    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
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
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .allowed
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        // The road bleeds 8 pt past the row on both ends (owner 2026-12-16:
        // «-mx-8 px-8»): the row keeps 8 pt of air off the melted edge, and
        // the melt's room reaches 8 pt past it — the smear no longer stands
        // pressed to the edge. Top and bottom keep the glass's swell.
        contentInsets = NSEdgeInsets(top: Self.spill, left: Self.spill, bottom: Self.spill, right: Self.spill)
        contentView = LevelClip()
        contentView.drawsBackground = false
        documentView = tabs
        tabs.translatesAutoresizingMaskIntoConstraints = true
        translatesAutoresizingMaskIntoConstraints = !pinned
        wantsLayer = true
        heightAnchor.constraint(equalToConstant: tabs.intrinsicContentSize.height + 2 * Self.spill).isActive = true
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
            if let open { self?.tabs.scrollToVisible(open.insetBy(dx: -32, dy: 0)) }
        }
        rememberedX = -Self.spill
        fit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func fit() {
        let most = max(80, room - headroom)
        let size = tabs.intrinsicContentSize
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
        guard bounds.width != rested else { return }
        let first = rested == 0
        rested = bounds.width
        let end = max(-Self.spill, tabs.frame.width - bounds.width + Self.spill)
        let x = first ? -Self.spill : min(max(rememberedX, -Self.spill), end)
        contentView.scroll(to: NSPoint(x: x, y: -Self.spill))
        reflectScrolledClipView(contentView)
        if first { tabs.scrollToVisible(tabs.openFrame.insetBy(dx: -32, dy: 0)) }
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
        let docW = tabs.frame.width
        let over = docW - (bounds.width - 2 * Self.spill)
        let end = max(-Self.spill, docW - (bounds.width - 2 * Self.spill))
        let minX = contentView.bounds.minX
        let bLeft = max(0, -Self.spill - minX)
        let bRight = max(0, minX - end)
        let banding = bLeft > 0.5 || bRight > 0.5
        guard over > 0.5 || banding, bounds.width > 64, docW > 1 else {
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
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            fade.colors = stops.map { $0.ink }
            fade.locations = stops.map { NSNumber(value: Double(($0.x - lo) / (hi - lo))) }
            fade.frame = CGRect(x: lo, y: -pad, width: hi - lo, height: tabs.bounds.height + 2 * pad)
        }
        // The left edge: the head has left the road, and the melt deepens
        // while the head is still close to it (owner 2026-12-16).
        var left = Stops(); var lastL: CGFloat = 0
        if over > 0.5, bLeft <= 0.5 {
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
        let visRight = minX + bounds.width - Self.spill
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
        tabs.meltGlass(fade)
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
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        rect.origin.y = -TabScroller.spill
        return rect
    }
}

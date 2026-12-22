import AppKit
import YattFFIBindings
import YattUI

/// The column's blocks as pictures, laid over the editor while a task is
/// dragged, so they can slide without the text being laid out again.
final class DragStage: NSView {
    override var isFlipped: Bool { true }
}

/// The six dots that stand where the checkbox was while a task is dragged
/// (Sketch «Item that being dragged» C63C6A63).
private final class DragHandle: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        for x in [CGFloat(5), 9] {
            for y in [CGFloat(3), 7, 11] {
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 2, height: 2)).fill()
            }
        }
    }
}

/// Dragging a task between places (owner 2026-12-12): smooth; the blocks part
/// to show a gap as tall as the dragged one; its own place closes the moment
/// it is pulled out.
@MainActor
final class TaskDrag {
    private struct Lane {
        let column: ColumnId
        let editor: ColumnTextView
        let stage: DragStage
        /// The rows, without the dragged one and its subtasks.
        var blocks: [(block: ColumnTextView.Block, view: NSImageView)]
        /// What stands under the last row (the placeholder), moving with it.
        var tail: NSImageView?
        /// The connectors, redrawn every frame over the pictures.
        let tree: CAShapeLayer
        /// Where the text starts in the editor, for the connectors.
        let textX: CGFloat
        /// Where the task would land (Sketch «Drop preview» 6B3EB133).
        let preview: DragStage
    }

    /// The card and the preview, inside the block they stand for: 12 from the
    /// column's sides, 8 above and below the text.
    private static let inset = CGSize(width: Layout.listPadX, height: Layout.rowSpacing / 2 - 8)

    /// Where the carried card is, in the window, while it is in hand; `nil`
    /// once it is let go. The onboarding's popover rides along.
    static var onCarry: ((NSRect?) -> Void)?

    private let store: BoardStore
    private let editors: [(ColumnId, ColumnTextView)]
    private var lanes: [Lane] = []
    private var card = NSView()
    private var face = NSView()
    /// Stands over the checkbox; fades in on the lift and out on the landing.
    private var handle = NSView()
    /// The lifted checkbox, giving its place to the handle and taking it back.
    private var box = NSImageView()
    /// The lead's picture and the count written over it while a stack is
    /// carried (as v1 did).
    private var photo = NSView()
    /// The picture in two: the lifted task's words, and what hangs under
    /// them, which glides when the words take a line more or less.
    private let words = NSImageView()
    private let under = NSImageView()
    private var split: CGFloat = 0
    private var count: NSTextField?
    private var gathered: CGFloat = 0
    /// The card's fill, rim and shadows, fading the same way.
    private var chrome = NSView()
    private var height: CGFloat = 0
    /// The lifted task and its subtasks, their column, and the level the
    /// card's picture is wrapped for.
    private var lifting: (editor: ColumnTextView, rows: [String])?
    private var wrapped = 0
    /// Mouse position inside the card, from its top-left corner.
    private var grab = CGPoint.zero
    private var target: (lane: Int, index: Int)?
    /// Levels under the task above the gap, chosen by pulling sideways (as
    /// layers nest in Figma).
    private var depth = 0
    /// The level the task was lifted from.
    private var home = 0
    /// The card's left edge, right of its block's: it starts at its level.
    private var shift: CGFloat = 0
    private var origin: (lane: Int, index: Int) = (0, 0)
    private var trees: Frames?
    private var rowId = ""
    /// Everything carried, top to bottom: one task, or all the picked ones.
    private var carried: [String] = []
    private var picked: Set<String> = []
    /// The tasks in hand, to draw their branches once they have landed.
    private var moved: Set<String> = []
    /// The play glass of the lifted rows, from the card picture's top left.
    private var cardBadges: [NSRect] = []
    private var cardGlasses: [NSView] = []
    /// ⌥ held as the drag began: the tasks stay and copies are carried.
    private var copying = false
    private var adopted: Set<String> = []

    /// The rest of a carried stack: a sheet each, under the card, trailing
    /// it on a spring of its own.
    private struct Sheet {
        let view: DragStage
        /// Where it was lifted from, in the root.
        let home: NSRect
        /// The block's height in the column, and its picture's left trim.
        let height: CGFloat
        var velocity = CGVector.zero
        var at: CGPoint
    }

    private var sheets: [Sheet] = []
    private var extras: [(image: NSImage?, frame: NSRect, depth: Int)] = []
    /// How many of a stack trail behind the card. The rest only count — a sheet each made a big pick
    /// crawl.
    private static let shown = 6
    private var settling = false
    /// The space tabs: a task dropped on one moves to that space.
    var tabs: SpaceTabs?
    private var tab: (id: String, frame: NSRect)?
    private var source: ColumnId = .backlog

    init(store: BoardStore, editors: [(ColumnId, ColumnTextView)]) {
        self.store = store
        self.editors = editors
    }

    func run(taskId: String, from column: ColumnId, event: NSEvent) {
        guard let window = editors.first?.1.window else { return }
        // The card rides over the space tabs, which live in the titlebar
        // (owner 2026-12-17): the drag's root is the titlebar container, and
        // the card lands above them. Every conversion goes through
        // `root`, so the math does not care which view it is.
        // The window's own frame view: the tabs stand on it, and in full
        // screen the titlebar is another window.
        let root = window.contentView?.superview ?? window.contentView
        guard let root else { return }
        if let editor = editors.first(where: { $0.0 == column })?.1 {
            let roots = editor.allRoots
            if roots.count > 1, roots.contains(where: { $0.taskId == taskId }) {
                picked = Set(roots.map(\.taskId))
            }
            // No plates in the pictures.
            editor.setSelectedRange(NSRange(location: editor.selectedRange().location, length: 0))
            editor.clearPick()
        }
        window.makeFirstResponder(nil)
        source = column
        guard lift(taskId: taskId, from: column, event: event, root: root) else {
            tearDown()
            return
        }
        NSCursor.closedHand.push()
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 1.0 / 60)
        var mouse = event.locationInWindow
        var cancelled = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic, .keyDown]) {
            if next.type == .keyDown {
                guard next.keyCode == 53 else { continue }
                cancelled = true
                break
            }
            // Past the window's edge the system's drag takes over.
            if next.type != .periodic, !window.frame.contains(window.convertPoint(toScreen: next.locationInWindow)) {
                mouse = next.locationInWindow
                if next.type == .leftMouseDragged, let view = window.contentView {
                    NSEvent.stopPeriodicEvents()
                    NSCursor.pop()
                    handOver(next, from: view, root: root)
                    return
                }
                cancelled = true
                break
            }
            if copying, next.type == .leftMouseDragged { NSCursor.dragCopy.set() }
            if next.type == .leftMouseUp {
                // Where it was let go counts, even with no move in between.
                follow(next.locationInWindow, root: root)
                break
            }
            if next.type == .leftMouseDragged { mouse = next.locationInWindow }
            autoscroll(mouse)
            follow(mouse, root: root)
        }
        NSEvent.stopPeriodicEvents()
        NSCursor.pop()
        if cancelled {
            target = nil
            tab = nil
        }
        drop(root: root)
    }

    // MARK: - Out of the window

    private var carrier: TextCarrier?
    /// The card in its own window, while it is out of the board's.
    private var out: DragOut?

    /// The tasks go on as text in the system's drag, which reports back here:
    /// over the window the board's card is in hand again.
    private func handOver(_ event: NSEvent, from view: NSView, root: NSView) {
        guard let window = view.window else { return }
        @MainActor func mouse() -> NSPoint { window.convertPoint(fromScreen: NSEvent.mouseLocation) }
        let step: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let screen = NSEvent.mouseLocation
            if window.frame.contains(screen) {
                if out != nil {
                    out?.close()
                    out = nil
                    carry(out: false)
                }
                autoscroll(mouse())
                follow(mouse(), root: root)
            } else {
                if out == nil {
                    carry(out: true)
                    DropTarget.all.forEach { $0.wake() }
                    out = DragOut(face: face, card: view.convert(card.bounds, from: card), at: screen, in: view)
                }
                out?.move(to: screen)
            }
        }
        // Held still at a column's edge it scrolls on.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in MainActor.assumeIsolated { step() } }
        let carrier = TextCarrier(moved: step) { [weak self] in
            timer.invalidate()
            guard let self else { return }
            // Escape ends the system's drag too, and only the key tells.
            let escaped = CGEventSource.keyState(.combinedSessionState, key: 53)
            let screen = NSEvent.mouseLocation
            let outside = !window.frame.contains(screen)
            out?.close()
            out = nil
            if outside, !escaped {
                _ = DropTarget.all.contains { $0.take(self.carried, self.editors.map(\.1), screen) }
            }
            if outside { place(mouse(), root: root) } else { follow(mouse(), root: root) }
            carry(out: false)
            if outside || escaped {
                target = nil
                tab = nil
            }
            self.carrier = nil
            drop(root: root)
        }
        self.carrier = carrier
        RunLoop.main.add(timer, forMode: .common)
        step()
        carrier.begin(text, from: view, event: event)
    }

    /// The carried tasks as ⌘C writes them.
    private var text: String {
        carried.flatMap { id -> [String] in
            guard let editor = editors.first(where: { $0.1.rows.contains { $0.id == id } })?.1,
                  let at = editor.rows.firstIndex(where: { $0.id == id }) else { return [] }
            return editor.rows[at..<editor.subtreeEnd(at)].map { DragOut.line($0, under: editor.rows[at]) }
        }.joined(separator: "\n")
    }

    /// The board's card steps aside while the other one is out.
    private func carry(out: Bool) {
        if out {
            target = nil
            tab = nil
            tabs?.highlight(nil)
            lanes.indices.forEach { arrange($0, animated: true) }
        }
        ([card] + sheets.map(\.view)).forEach { $0.isHidden = out }
    }

    // MARK: - Lift

    private func lift(taskId: String, from column: ColumnId, event: NSEvent, root: NSView) -> Bool {
        var lifted: (image: NSImage, frame: NSRect, editor: ColumnTextView)?
        var checkbox = NSRect.zero
        func picture(_ frame: NSRect, of editor: ColumnTextView) -> NSImage? {
            guard frame.width > 0, frame.height > 0,
                  let rep = editor.bitmapImageRepForCachingDisplay(in: frame)
            else { return nil }
            editor.cacheDisplay(in: frame, to: rep)
            let image = NSImage(size: frame.size)
            image.addRepresentation(rep)
            return image
        }
        copying = event.modifierFlags.contains(.option)
        // Picked in other columns: they join the stack after these.
        var others: [(rowId: String, taskId: String, extra: (NSImage?, NSRect, Int)?)] = []
        for (laneColumn, editor) in editors {
            editor.rendersAll = true
            editor.bareBadges = true
            defer {
                editor.bareBadges = false
                editor.rendersAll = false
                editor.hidesTree = false
            }
            let top = editor.blocksTop
            var rows = editor.rowBlocks()
            let bottom = rows.last?.frame.maxY ?? top
            // The dragged row goes with everything nested under it.
            let lead = picked.isEmpty ? taskId : rows.first { picked.contains($0.taskId) }?.taskId
            if laneColumn == column, let start = rows.firstIndex(where: { $0.taskId == lead }) {
                var end = start + 1
                while end < rows.count, rows[end].lastDepth > rows[start].lastDepth { end += 1 }
                let frame = rows[start..<end].reduce(rows[start].frame) { $0.union($1.frame) }
                home = rows[start].lastDepth
                depth = home
                rowId = rows[start].rowId
                height = frame.height
                origin = (lanes.count, start)
                if let mark = editor.checkboxFrame(of: rowId) {
                    checkbox = mark.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    let around = mark.insetBy(dx: -2, dy: -2)
                    box = NSImageView(frame: around.offsetBy(dx: -frame.minX, dy: -frame.minY))
                    box.image = picture(around, of: editor)
                    box.imageScaling = .scaleNone
                }
                editor.liftedRow = rowId
                editor.display()
                if let image = picture(frame, of: editor) { lifted = (image, frame, editor) }
                lifting = (editor, rows[start..<end].map(\.rowId))
                wrapped = home
                split = editor.textEnd(of: rows[start].rowId, block: rows[start].frame.height)
                cardBadges = editor.videoBadges(in: frame).map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
                editor.liftedRow = nil
                editor.needsDisplay = true
                if !copying { rows.removeSubrange(start..<end) }
                carried = [rowId]
                moved = [taskId]
                var next = copying ? end : start
                while next < rows.count {
                    guard picked.contains(rows[next].taskId) else { next += 1; continue }
                    var last = next + 1
                    while last < rows.count, rows[last].lastDepth > rows[next].lastDepth { last += 1 }
                    carried.append(rows[next].rowId)
                    moved.insert(rows[next].taskId)
                    let whole = rows[next..<last].reduce(rows[next].frame) { $0.union($1.frame) }
                    let image = extras.count < Self.shown ? picture(whole, of: editor) : nil
                    extras.append((image, editor.convert(whole, to: root), rows[next].lastDepth))
                    if copying { next = last } else { rows.removeSubrange(next..<last) }
                }
            } else if laneColumn != column, !picked.isEmpty {
                var next = 0
                while next < rows.count {
                    guard picked.contains(rows[next].taskId) else { next += 1; continue }
                    var last = next + 1
                    while last < rows.count, rows[last].lastDepth > rows[next].lastDepth { last += 1 }
                    let whole = rows[next..<last].reduce(rows[next].frame) { $0.union($1.frame) }
                    let image = others.count < Self.shown ? picture(whole, of: editor) : nil
                    others.append((rows[next].rowId, rows[next].taskId, (
                        image, editor.convert(whole, to: root), rows[next].lastDepth
                    )))
                    if copying { next = last } else { rows.removeSubrange(next..<last) }
                }
            }
            // The card keeps its own inner connectors; the rows left behind
            // are pictured without any.
            editor.hidesTree = true
            editor.display()
            var views: [(ColumnTextView.Block, NSImageView)] = []
            for block in rows {
                guard let image = picture(block.frame, of: editor) else { continue }
                let view = NSImageView(frame: block.frame.offsetBy(dx: -1, dy: -top))
                view.image = image
                view.imageScaling = .scaleNone
                for badge in editor.videoBadges(in: block.frame) {
                    Self.addGlass(to: view, at: badge.origin.x - block.frame.minX, top: badge.minY - block.frame.minY)
                }
                views.append((block, view))
            }
            var tail: NSImageView?
            let rest = NSRect(x: 0, y: bottom, width: editor.bounds.width, height: editor.bounds.height - bottom)
            if let image = picture(rest, of: editor) {
                tail = NSImageView(frame: rest.offsetBy(dx: -1, dy: -top))
                tail?.image = image
                tail?.imageScaling = .scaleNone
            }
            let stage = DragStage()
            stage.wantsLayer = true
            let preview = DragStage()
            preview.wantsLayer = true
            preview.layer?.cornerRadius = Layout.cardRadius
            preview.layer?.cornerCurve = .continuous
            preview.alphaValue = 0
            editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                stage.layer?.backgroundColor = Palette.contentBG.cgColor
                preview.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.03).cgColor
            }
            stage.addSubview(preview)
            let tree = CAShapeLayer()
            tree.fillColor = nil
            tree.lineWidth = Layout.treeLineWidth
            tree.lineCap = .round
            tree.zPosition = 1
            editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                tree.strokeColor = Palette.opaqueTreeLine().cgColor
            }
            stage.layer?.addSublayer(tree)
            lanes.append(Lane(
                column: laneColumn, editor: editor, stage: stage, blocks: views, tail: tail,
                tree: tree, textX: editor.textContainerOrigin.x, preview: preview
            ))
        }
        guard let lifted else { return false }
        for other in others {
            carried.append(other.rowId)
            moved.insert(other.taskId)
            if let extra = other.extra { extras.append(extra) }
        }

        // The card under the mouse.
        let inRoot = lifted.editor.convert(lifted.frame, to: root)
        let mouse = root.convert(event.locationInWindow, from: nil)
        grab = CGPoint(
            x: mouse.x - inRoot.minX,
            y: root.isFlipped ? mouse.y - inRoot.minY : inRoot.maxY - mouse.y
        )
        makeCard(lifted.image, frame: inRoot, checkbox: checkbox, in: lifted.editor, root: root)

        // The stages start where the columns are now: its place still open.
        target = origin
        for (index, lane) in lanes.enumerated() {
            let top = lane.editor.blocksTop
            let total = lane.blocks.reduce(height) { $0 + $1.block.frame.height }
            lane.stage.frame = NSRect(
                x: 1, y: top, width: lane.editor.bounds.width - 2,
                height: max(lane.editor.bounds.height - top, total + 40)
            )
            lane.tail.map { lane.stage.addSubview($0) }
            arrange(index, animated: false)
            lane.blocks.forEach { lane.stage.addSubview($0.view) }
            lane.editor.addSubview(lane.stage)
        }
        if let board = sequence(first: lifted.editor as NSView, next: \.superview).first(where: { $0 is BoardView }) {
            edge = board.convert(board.safeAreaRect, to: root).maxX
            if let board = board as? BoardView {
                header = root.convert(NSPoint(x: 0, y: board.headerLine), from: board).y
            }
        }
        root.addSubview(card)
        makeSheets(in: lifted.editor, root: root)
        if carried.count > 1 {
            writeCount()
            gather(to: 1)
        }
        drawTrees()
        trees?.stop()
        trees = Frames { [weak self] in
            self?.drawTrees()
            self?.trail()
            self?.veil()
        }
        Glide.alpha(chrome, to: 1, law: Motion.faster.eased)
        swap(to: 1)
        return true
    }

    /// Sketch «Item that being dragged»: radius 12, the window's fill, a 1 pt
    /// rim inside at 10%, three soft shadows, a handle for the checkbox.
    private func makeCard(_ image: NSImage, frame: NSRect, checkbox: NSRect, in editor: ColumnTextView, root: NSView) {
        let inset = Self.inset
        shift = inset.width + CGFloat(home) * Layout.nestingStep
        var bounds = frame.insetBy(dx: inset.width, dy: inset.height)
        // As wide as the place it will drop into: from its level to the end
        // of the column.
        bounds.origin.x = frame.minX + shift
        bounds.size.width = frame.width - inset.width - shift
        card = DragStage(frame: bounds)
        card.wantsLayer = true
        card.layer?.masksToBounds = false
        let shape = TaskImages.continuous(card.bounds, Layout.cardRadius).cgPath
        face = DragStage(frame: card.bounds)
        face.wantsLayer = true
        face.layer?.cornerRadius = Layout.cardRadius
        face.layer?.cornerCurve = .continuous
        face.layer?.masksToBounds = true
        chrome = DragStage(frame: card.bounds)
        chrome.wantsLayer = true
        chrome.layer?.masksToBounds = false
        chrome.alphaValue = 0
        let skin = CALayer()
        skin.frame = card.bounds
        skin.cornerRadius = Layout.cardRadius
        skin.cornerCurve = .continuous
        skin.borderWidth = 1
        editor.effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = Palette.contentBG.cgColor
            skin.backgroundColor = fill
            skin.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            for (y, blur) in [(CGFloat(4), CGFloat(16)), (2, 8), (0, 4)] {
                let shadow = CALayer()
                shadow.frame = self.card.bounds
                shadow.shadowPath = shape
                shadow.shadowColor = NSColor.black.cgColor
                shadow.shadowOpacity = 0.025
                shadow.shadowRadius = blur / 2
                // The card is flipped: a positive offset falls downwards.
                shadow.shadowOffset = CGSize(width: 0, height: y)
                self.chrome.layer?.addSublayer(shadow)
            }
        }
        chrome.layer?.addSublayer(skin)
        let picture = DragStage(frame: NSRect(
            x: -shift, y: -inset.height, width: frame.width, height: frame.height
        ))
        for half in [words, under] {
            half.imageScaling = .scaleNone
            half.imageAlignment = .alignTopLeft
            picture.addSubview(half)
        }
        halve(image)
        under.setFrameOrigin(NSPoint(x: 0, y: split))
        cardGlasses.forEach { $0.removeFromSuperview() }
        cardGlasses = cardBadges.map { Self.addGlass(to: under, at: $0.minX, top: $0.minY - split) }
        picture.wantsLayer = true
        face.layerUsesCoreImageFilters = true
        face.addSubview(picture)
        photo = picture

        // Over the task's own checkbox.
        handle = DragHandle(frame: checkbox.offsetBy(dx: -shift, dy: -inset.height))
        handle.wantsLayer = true
        handle.alphaValue = 0
        box.wantsLayer = true
        box.frame = box.frame.offsetBy(dx: -shift, dy: -inset.height)
        face.addSubview(box)
        face.addSubview(handle)
        card.addSubview(chrome)
        card.addSubview(face)
    }

    private func makeSheets(in editor: ColumnTextView, root: NSView) {
        // The lowest first, so each nearer one lies over it.
        for extra in extras.prefix(Self.shown) {
            let shift = Self.inset.width + CGFloat(extra.depth) * Layout.nestingStep
            let start = NSRect(
                x: extra.frame.minX + shift, y: extra.frame.minY + Self.inset.height,
                width: extra.frame.width - Self.inset.width - shift,
                height: extra.frame.height - 2 * Self.inset.height
            )
            let view = DragStage(frame: start)
            view.wantsLayer = true
            view.layer?.cornerRadius = Layout.cardRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
            view.layer?.borderWidth = 1
            editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = Palette.contentBG.cgColor
                view.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
            }
            let picture = NSImageView(frame: NSRect(
                x: -shift, y: -Self.inset.height, width: extra.frame.width, height: extra.frame.height
            ))
            picture.image = extra.image
            picture.imageScaling = .scaleNone
            view.addSubview(picture)
            root.addSubview(view, positioned: .below, relativeTo: sheets.last?.view ?? card)
            sheets.append(Sheet(view: view, home: start, height: extra.frame.height, at: start.origin))
        }
    }

    /// "2 задачи" in the middle of the card, keeping there as it widens.
    private func writeCount() {
        let label = NSTextField(labelWithString: Self.tasks(carried.count))
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = Palette.textPrimary
        label.alignment = .center
        label.wantsLayer = true
        label.alphaValue = 0
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: (face.bounds.height - height) / 2, width: face.bounds.width, height: height)
        label.autoresizingMask = [.width]
        face.addSubview(label)
        count = label
    }

    private static func tasks(_ n: Int) -> String {
        guard L10n.locale == "ru" else { return "\(n) tasks" }
        let word = switch (n % 10, n % 100) {
        case (1, let r) where r != 11: "задача"
        case (2...4, let r) where !(12...14).contains(r): "задачи"
        default: "задач"
        }
        return "\(n) \(word)"
    }

    /// Carried (1), a stack says how many it is instead of what: the lead
    /// blurs under the count and the rest go blank. Let go (0), the words
    /// come back.
    private func gather(to target: CGFloat) {
        guard count != nil else { return }
        Glide.value(self, "gather", from: gathered, to: target, law: Motion.fast.eased) { [weak self] value in
            guard let self else { return }
            gathered = value
            let t = min(max(value, 0), 1)
            count?.alphaValue = t
            photo.alphaValue = 1 - 0.75 * t
            let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 6 * t])
            photo.contentFilters = t > 0.02 ? [blur].compactMap { $0 } : []
            sheets.forEach { $0.view.subviews.first?.alphaValue = 1 - t }
        }
    }

    /// Where the columns end and the inspector begins, in the root.
    private var edge: CGFloat = .greatestFiniteMagnitude
    /// The line under the column headers, in the root.
    private var header: CGFloat = 0
    /// How far the part over the inspector has been taken away: 0 while
    /// carried, 1 once let go.
    private var shut: CGFloat = 0

    /// Let go, what hangs over the inspector or over the header leaves
    /// softly: the column under it ends there, and would have cut it all at
    /// once.
    private func veil() {
        guard shut > 0, let root = card.superview else { return }
        let soft: CGFloat = 24, band: CGFloat = 16, spare: CGFloat = 40
        for view in [card] + sheets.map(\.view) {
            let size = view.frame.size
            let whole = size.width + soft + spare
            let cut = whole + (edge - view.frame.minX - whole) * shut
            // How far down its own face the header's line runs; rows stand
            // well over half the band below it, so a settled card is whole.
            let line = view.convert(NSPoint(x: 0, y: header), from: root).y
            let top = -spare + (line - band / 2 + spare) * shut
            let aside = cut < whole, under = top > -spare + 0.5 && line + band / 2 > -spare
            guard aside || under else {
                view.layer?.mask = nil
                continue
            }
            let mask = view.layer?.mask as? CAGradientLayer ?? CAGradientLayer()
            let down = mask.mask as? CAGradientLayer ?? CAGradientLayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Room for the shadows on the free sides.
            let width = max(min(cut, whole) + spare, 1), height = size.height + 2 * spare
            mask.frame = CGRect(x: -spare, y: -spare, width: width, height: height)
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor,
                           aside ? NSColor.clear.cgColor : NSColor.black.cgColor]
            mask.locations = [0, NSNumber(value: Double(max(0, 1 - soft / width))), 1]
            let from = under ? min(max((top + spare) / height, 0), 1) : 0
            let to = under ? min(max((top + band + spare) / height, from), 1) : 0
            down.frame = mask.bounds
            // The card is flipped; its layer's unit space runs downwards too.
            let flipped = view.layer?.contentsAreFlipped() ?? true
            down.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
            down.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
            down.colors = [under ? NSColor.clear.cgColor : NSColor.black.cgColor,
                           under ? NSColor.clear.cgColor : NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.black.cgColor]
            down.locations = [0, NSNumber(value: Double(from)), NSNumber(value: Double(to)), 1]
            mask.mask = down
            view.layer?.mask = mask
            CATransaction.commit()
        }
    }

    /// One frame of the stack: each sheet is pulled to its place under the
    /// card and leans the way it is moving.
    private func trail() {
        guard !settling, !sheets.isEmpty, let root = card.superview else { return }
        // Pulled by a task further down, the stack comes up to the cursor.
        grab.y += (min(max(grab.y, 8), max(height - 8, 8)) - grab.y) * 0.1
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let down: CGFloat = root.isFlipped ? 1 : -1
        for index in sheets.indices {
            var sheet = sheets[index]
            // At rest they lie dead under the card, nothing peeking; moved,
            // each further one lags more and they fan out.
            let goal = card.frame.origin
            let pull = 0.055 / (1 + 0.5 * CGFloat(index))
            sheet.velocity.dx = (sheet.velocity.dx + (goal.x - sheet.at.x) * pull) * 0.76
            sheet.velocity.dy = (sheet.velocity.dy + (goal.y - sheet.at.y) * pull) * 0.76
            sheet.at.x += sheet.velocity.dx
            sheet.at.y += sheet.velocity.dy
            if calm { sheet.at = goal }
            let size = sheet.view.frame.size
            sheet.view.frameCenterRotation = 0
            sheet.view.frame = NSRect(
                origin: sheet.at,
                size: NSSize(
                    width: size.width + (card.frame.width - size.width) * 0.15,
                    height: size.height + (card.frame.height - size.height) * 0.15
                )
            )
            if !calm { sheet.view.frameCenterRotation = max(-1.5, min(1.5, -sheet.velocity.dx * 0.15)) }
            sheets[index] = sheet
        }
    }

    /// The sheet glides from the stack to `frame`.
    private func unfold(_ index: Int, to frame: NSRect) {
        let view = sheets[index].view
        view.frameCenterRotation = 0
        let from = view.frame.size
        Glide.value(view, "sheet", from: 0, to: 1, law: Motion.normal.eased) { t in
            view.setFrameSize(NSSize(
                width: from.width + (frame.width - from.width) * t,
                height: from.height + (frame.height - from.height) * t
            ))
        }
        Glide.origin(view, to: frame.origin, spring: Motion.normal.eased)
    }

    /// The card takes the width of its drop place, edges and shadows along.
    private func fit(_ width: CGFloat) {
        let (card, face, chrome) = (card, face, chrome)
        Glide.value(
            card, "w", from: card.frame.width, to: width, law: PointSpring(spring: Motion.faster.eased)
        ) { [weak self] width in
            for view in [card, face, chrome] {
                view.setFrameSize(NSSize(width: width, height: view.frame.height))
            }
            self?.dress(card.bounds)
        }
    }

    /// The card's words wrap as they will at the level in hand, so nothing
    /// jumps when it is let go: the lines break at once, the card grows or
    /// shrinks to them smoothly.
    private func rewrap() {
        guard depth != wrapped, let lifting,
              let image = lifting.editor.picture(of: lifting.rows, shifted: depth - home)
        else { return }
        wrapped = depth
        let inset = Self.inset
        let from = under.frame.minY
        split = image.split
        halve(image.image)
        // The pictures moved in with their level; the glass goes with them.
        // Our own views only: an image view has subviews of its own.
        for (glass, badge) in zip(cardGlasses, cardBadges) {
            Self.place(glass, at: badge.minX + CGFloat(depth - home) * Layout.nestingStep, top: badge.minY - split)
        }
        photo.frame = NSRect(
            x: -(inset.width + CGFloat(depth) * Layout.nestingStep), y: -inset.height,
            width: image.image.size.width, height: image.image.size.height
        )
        height = image.image.size.height
        Glide.value(under, "y", from: from, to: split, law: PointSpring(spring: Motion.fast.eased)) { [weak self] y in
            self?.under.setFrameOrigin(NSPoint(x: 0, y: y))
        }
        let tall = height - 2 * inset.height
        // Its top stays where it is in the hand.
        let upright = card.superview?.isFlipped != true
        Glide.value(card, "h", from: card.frame.height, to: tall, law: PointSpring(spring: Motion.fast.eased)) { [weak self] now in
            guard let self else { return }
            let top = upright ? card.frame.maxY : card.frame.minY
            for view in [card, face, chrome] {
                view.setFrameSize(NSSize(width: view.frame.width, height: now))
            }
            if upright { card.setFrameOrigin(NSPoint(x: card.frame.minX, y: top - now)) }
            count?.setFrameOrigin(NSPoint(x: 0, y: (now - (count?.frame.height ?? 0)) / 2))
            dress(card.bounds)
        }
    }

    @discardableResult
    private static func addGlass(to view: NSView, at x: CGFloat, top: CGFloat) -> NSView {
        let glass = TaskImages.playGlass()
        view.addSubview(glass)
        place(glass, at: x, top: top)
        return glass
    }

    private static func place(_ glass: NSView, at x: CGFloat, top: CGFloat) {
        guard let view = glass.superview else { return }
        glass.setFrameOrigin(NSPoint(x: x, y: view.isFlipped ? top : view.bounds.height - top - glass.frame.height))
    }

    /// Cuts the picture where the lifted task's words end.
    private func halve(_ image: NSImage) {
        guard let shot = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scale = CGFloat(shot.width) / image.size.width
        let cut = min(max((split * scale).rounded(), 1), CGFloat(shot.height))
        func part(_ y: CGFloat, _ height: CGFloat) -> NSImage? {
            shot.cropping(to: CGRect(x: 0, y: y, width: CGFloat(shot.width), height: height)).map {
                NSImage(cgImage: $0, size: NSSize(width: image.size.width, height: CGFloat($0.height) / scale))
            }
        }
        words.image = part(0, cut)
        words.frame = NSRect(x: 0, y: 0, width: image.size.width, height: cut / scale)
        let rest = CGFloat(shot.height) - cut
        under.image = rest > 0 ? part(cut, rest) : nil
        under.setFrameSize(NSSize(width: image.size.width, height: rest / scale))
    }

    /// The card's fill and shadows at its size.
    private func dress(_ bounds: NSRect) {
        let shape = TaskImages.continuous(bounds, Layout.cardRadius).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in chrome.layer?.sublayers ?? [] {
            layer.frame = bounds
            if layer.shadowOpacity > 0 { layer.shadowPath = shape }
        }
        CATransaction.commit()
    }

    /// The checkbox turns into the handle (1) and back (0) by a fade.
    private func swap(to target: CGFloat) {
        let (box, handle) = (box, handle)
        Glide.value(handle, "swap", from: 1 - target, to: target, law: Motion.fast.eased) { t in
            box.alphaValue = min(max(1 - t, 0), 1)
            handle.alphaValue = min(max(t, 0), 1)
        }
    }

    // MARK: - Tree

    private func drawTrees() {
        for (number, lane) in lanes.enumerated() {
            var rows: [(top: CGFloat, depth: Int, height: CGFloat, open: Bool)] = lane.blocks.map {
                ($0.view.frame.minY, $0.block.lastDepth, $0.block.frame.height,
                 $0.block.taskId == ColumnTextView.openTaskId)
            }
            // The drop place takes its own branch.
            if let target, target.lane == number {
                rows.insert((lane.preview.frame.minY - Self.inset.height, depth, height, false), at: target.index)
            }
            let path = CGMutablePath()
            // No branch to the drop place: it is not at rest.
            let gap = target?.lane == number ? target?.index : nil
            for (index, row) in rows.enumerated() where row.depth > 0 && index != gap && !row.open {
                guard let parent = rows[..<index].last(where: { $0.depth == row.depth - 1 }) else { continue }
                let textTop = Layout.rowSpacing / 2
                // The drop place has no branch, so it does not carry the
                // trunk on: the row above it closes with its round corner.
                let next = rows.indices.dropFirst(index + 1).first { $0 != gap && rows[$0].depth <= row.depth }
                    .map { rows[$0] }
                if let branch = lane.editor.treePath(
                    depth: CGFloat(row.depth),
                    // From under the open task's outline, as at rest.
                    startY: parent.open
                        ? parent.top + parent.height - Self.inset.height + 6
                        : parent.top + textTop + Typography.taskLineHeight + 2.5,
                    centerY: row.top + textTop + Typography.taskLineHeight / 2,
                    originX: lane.textX - 1,
                    last: next.map { $0.depth < row.depth } ?? true
                ) {
                    path.addPath(branch)
                }
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            lane.tree.frame = lane.stage.bounds
            lane.tree.path = path
            let dots = TreeStyle.current == .dots
            lane.tree.fillColor = dots ? lane.tree.strokeColor : nil
            lane.tree.lineWidth = dots ? 0 : Layout.treeLineWidth
            CATransaction.commit()
        }
    }

    // MARK: - Move

    private func arrange(_ lane: Int, animated: Bool) {
        var y: CGFloat = 0
        let preview = lanes[lane].preview
        if let target, target.lane == lane {
            let top = lanes[lane].blocks.prefix(target.index).reduce(0) { $0 + $1.block.frame.height }
            let indent = CGFloat(depth) * Layout.nestingStep
            let frame = NSRect(
                x: Self.inset.width - 1 + indent, y: top + Self.inset.height,
                width: lanes[lane].stage.frame.width + 2 - 2 * Self.inset.width - indent,
                height: height - 2 * Self.inset.height
            )
            // It appears where it is; after that it slides, edges together.
            if !animated || preview.alphaValue == 0 {
                preview.frame = frame
            } else {
                preview.setFrameSize(NSSize(width: preview.frame.width, height: frame.height))
                Glide.span(preview, x: frame.minX, width: frame.width, spring: Motion.faster.eased)
                Glide.value(
                    preview, "y", from: preview.frame.minY, to: frame.minY,
                    law: PointSpring(spring: Motion.faster.bouncy1)
                ) { preview.setFrameOrigin(NSPoint(x: preview.frame.minX, y: $0)) }
            }
            Glide.alpha(preview, to: 1, law: Motion.faster.eased)
        } else {
            Glide.alpha(preview, to: 0, law: Motion.faster.eased)
        }
        for (index, item) in lanes[lane].blocks.enumerated() {
            if let target, target.lane == lane, target.index == index { y += height }
            let point = NSPoint(x: -1, y: y)
            if animated {
                Glide.origin(item.view, to: point)
            } else {
                item.view.setFrameOrigin(point)
            }
            y += item.block.frame.height
        }
        if let tail = lanes[lane].tail {
            if let target, target.lane == lane, target.index == lanes[lane].blocks.count { y += height }
            let point = NSPoint(x: -1, y: y)
            if animated {
                Glide.origin(tail, to: point)
            } else {
                tail.setFrameOrigin(point)
            }
        }
    }

    private func place(_ mouse: NSPoint, root: NSView) {
        let point = root.convert(mouse, from: nil)
        card.setFrameOrigin(NSPoint(
            x: point.x - grab.x + shift,
            y: (root.isFlipped ? point.y - grab.y : point.y + grab.y - card.frame.height - 2 * Self.inset.height) + Self.inset.height
        ))
    }

    private func follow(_ mouse: NSPoint, root: NSView) {
        place(mouse, root: root)

        Self.onCarry?(card.convert(card.bounds, to: nil))

        var next: (lane: Int, index: Int)?
        var deep = home
        tab = tabs?.tab(at: mouse)
        tabs?.highlight(tab?.id)
        for (index, lane) in lanes.enumerated() {
            guard let scroll = lane.editor.enclosingScrollView else { continue }
            let x = scroll.convert(mouse, from: nil).x
            guard tab == nil, x >= 0, x < scroll.bounds.width else { continue }
            // The card's first line decides, against the closed-up column, so
            // the answer does not move when the gap does.
            let y = lane.stage.convert(mouse, from: nil).y - grab.y + min(height, 32) / 2
            var top: CGFloat = 0
            var slot = 0
            for item in lane.blocks {
                if y < top + item.block.frame.height / 2 { break }
                top += item.block.frame.height
                slot += 1
            }
            next = (index, slot)
            // Levels are pulled from where it was lifted; a level starts
            // halfway to its indent. Not shallower than the row below, or
            // that one would become its subtask.
            let pulled = lane.stage.convert(mouse, from: nil).x + 1 - grab.x
            // Where it was lifted it may come out a level in place: what
            // follows deeper then goes under it (owner 2026-12-13).
            let inPlace = index == origin.lane && slot == origin.index
            let least = !inPlace && slot < lane.blocks.count ? lane.blocks[slot].block.lastDepth : 0
            let most = slot > 0 ? lane.blocks[slot - 1].block.lastDepth + 1 : 0
            deep = min(max(home + Int(floor(pulled / Layout.nestingStep + 0.5)), least), most)
        }
        guard next?.lane != target?.lane || next?.index != target?.index || deep != depth else { return }
        depth = deep
        rewrap()
        let touched = Set([target?.lane, next?.lane].compactMap { $0 })
        target = next
        if let next {
            fit(lanes[next.lane].stage.frame.width + 2 - 2 * Self.inset.width - CGFloat(depth) * Layout.nestingStep)
        }
        touched.forEach { arrange($0, animated: true) }
    }

    private func autoscroll(_ mouse: NSPoint) {
        guard let target, let scroll = lanes[target.lane].editor.enclosingScrollView,
              let document = scroll.documentView
        else { return }
        let clip = scroll.contentView
        let y = clip.convert(mouse, from: nil).y - clip.bounds.minY
        let step: CGFloat = y < 40 ? -8 : y > clip.bounds.height - 40 ? 8 : 0
        guard step != 0 else { return }
        let limit = max(0, document.frame.height - clip.bounds.height)
        let next = min(max(clip.bounds.minY + step, -scroll.contentInsets.top), limit)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: next))
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: - Drop

    /// The card settles into the gap, then the task is really moved.
    private func drop(root: NSView) {
        tabs?.highlight(nil)
        settling = true
        gather(to: 0)
        // Wholly inside the inspector it stays whole: tasks will land there.
        let hangs = card.frame.minX < edge && card.frame.maxX > edge
        if hangs {
            Glide.value(self, "shut", from: 0, to: 1, law: Motion.normal.eased) { [weak self] in
                self?.shut = $0
                self?.veil()
            }
        }
        if let tab, let destination = store.destination(in: tab.id, from: source) {
            drop(into: destination, at: root.convert(tab.frame, from: nil), root: root)
            return
        }
        let place = target ?? origin
        let abandoned = target == nil
        if abandoned, copying || !sheets.isEmpty {
            depth = home
            rewrap()
            goHome(root: root)
            return
        }
        if target == nil {
            depth = home
            rewrap()
            target = origin
            fit(lanes[origin.lane].stage.frame.width + 2 - 2 * Self.inset.width - CGFloat(depth) * Layout.nestingStep)
            arrange(origin.lane, animated: true)
        }
        // The gap widens to take the whole stack, unfolded.
        let first = height
        if !sheets.isEmpty {
            height += extras.reduce(0) { $0 + $1.frame.height }
            arrange(place.lane, animated: true)
        }
        let lane = lanes[place.lane]
        let top = lane.blocks.prefix(place.index).reduce(0) { $0 + $1.block.frame.height }
        let landing = lane.stage.convert(
            NSRect(
                x: Self.inset.width - 1 + CGFloat(depth) * Layout.nestingStep, y: top + Self.inset.height,
                width: card.frame.width, height: card.frame.height
            ), to: root
        )
        // The parent is the nearest row above one level up; it goes before
        // the next row of its own level, if that one comes first.
        let rows = lane.blocks.map(\.block)
        let parent = depth == 0 ? nil : rows[..<place.index].last { $0.lastDepth == depth - 1 }?.rowId
        let after = rows[place.index...].first { $0.lastDepth <= depth }
        var moves: [Command] = []
        if !abandoned, copying || carried.count > 1 || place != origin || depth != home {
            let before = after?.lastDepth == depth ? after?.rowId : nil
            moves = carried.map {
                copying
                    ? .duplicate(id: $0, to: lane.column, parent: parent, before: before)
                    : .place(id: $0, to: lane.column, parent: parent, before: before)
            }
        }
        if !moves.isEmpty, !copying {
            var shallowest = Int.max
            for row in rows[place.index...].prefix(while: { $0.lastDepth > depth }) where row.lastDepth <= shallowest {
                shallowest = row.lastDepth
                moves.append(.place(id: row.rowId, to: lane.column, parent: rowId, before: nil))
                // Taken in by the task in hand: its branch is new as well.
                if let id = lane.editor.rows.first(where: { $0.id == row.rowId })?.taskId { adopted.insert(id) }
            }
        }
        // The open note's task keeps its outline: it lands as it flew.
        if !keepsOutline { Glide.alpha(chrome, to: 0, law: Motion.faster.eased) }
        swap(to: 0)
        Glide.alpha(lane.preview, to: 0, law: Motion.faster.eased)
        var below = first
        for index in sheets.indices {
            let frame = NSRect(
                x: landing.minX, y: top + below + Self.inset.height,
                width: lane.stage.frame.width + 2 - 2 * Self.inset.width - CGFloat(depth) * Layout.nestingStep,
                height: sheets[index].height - 2 * Self.inset.height
            )
            var target = lane.stage.convert(frame, to: root)
            target.origin.x = landing.minX
            unfold(index, to: target)
            sheets[index].view.layer?.borderWidth = 0
            below += sheets[index].height
        }
        // No bounce: it lands where the column will show it. A stack takes
        // the time its sheets need to open.
        Glide.origin(card, to: landing.origin, spring: sheets.isEmpty && !hangs ? Motion.faster.eased : Motion.normal.eased) {
            if !moves.isEmpty {
                do {
                    try self.store.dispatch(moves)
                } catch {
                    NSSound.beep()
                    self.store.reloadAll()
                }
            }
            // After the columns have redrawn.
            DispatchQueue.main.async { self.tearDown() }
        }
    }

    private var keepsOutline: Bool {
        moved == [ColumnTextView.openTaskId ?? ""] && sheets.isEmpty && lifting?.rows.count == 1
    }

    /// Let go nowhere: everything flies back to where it was taken from.
    private func goHome(root: NSView) {
        for index in sheets.indices { unfold(index, to: sheets[index].home) }
        let lane = lanes[origin.lane]
        lanes.forEach { Glide.alpha($0.stage, to: 0, law: Motion.normal.eased) }
        // The open note's task keeps its outline: it lands as it flew.
        if !keepsOutline { Glide.alpha(chrome, to: 0, law: Motion.faster.eased) }
        swap(to: 0)
        let top = lane.blocks.prefix(origin.index).reduce(0) { $0 + $1.block.frame.height }
        let back = lane.stage.convert(
            NSPoint(x: Self.inset.width - 1 + CGFloat(home) * Layout.nestingStep, y: top + Self.inset.height),
            to: root
        )
        Glide.origin(card, to: NSPoint(x: back.x, y: root.isFlipped ? back.y : back.y - card.frame.height),
                     spring: Motion.normal.eased) {
            DispatchQueue.main.async { self.tearDown() }
        }
    }

    /// The card goes into the tab, then the task is moved.
    private func drop(into column: ColumnId, at frame: NSRect, root: NSView) {
        for index in sheets.indices {
            unfold(index, to: NSRect(origin: NSPoint(x: frame.midX, y: frame.midY), size: .zero))
        }
        Glide.alpha(card, to: 0, law: Motion.normal.bouncy1)
        Glide.origin(card, to: NSPoint(
            x: frame.midX - card.frame.width / 2, y: frame.midY - card.frame.height / 2
        ), spring: Motion.slow.bouncy1) {
            do {
                // Each goes on top, so the last one first.
                try self.store.dispatch(self.carried.reversed().map {
                    self.copying
                        ? .duplicate(id: $0, to: column, parent: nil, before: nil)
                        : .place(id: $0, to: column, parent: nil, before: nil)
                })
            } catch {
                NSSound.beep()
                self.store.reloadAll()
            }
            DispatchQueue.main.async { self.tearDown() }
        }
    }

    /// The columns are drawn anew first, then the pictures go at once: a
    /// fade of two layers over the text dipped it and looked like a blink.
    private func tearDown() {
        Self.onCarry?(nil)
        drawTrees()
        trees?.stop()
        trees = nil
        let views = [card] + lanes.map(\.stage) + sheets.map(\.view)
        lanes.forEach {
            $0.editor.layoutSubtreeIfNeeded()
            $0.editor.display()
        }
        lanes = []
        editors.forEach { $0.1.connect(moved) }
        editors.forEach { $0.1.connect(adopted) }
        views.forEach { $0.removeFromSuperview() }
    }
}

/// Where every column and the board stood, to stand there again.
@MainActor
struct ScrollHold {
    private var spots: [(NSScrollView, NSPoint)] = []

    init(_ editors: [ColumnTextView]) {
        var seen: Set<ObjectIdentifier> = []
        for editor in editors {
            var view: NSView? = editor
            while let now = view {
                if let scroll = now as? NSScrollView, seen.insert(ObjectIdentifier(scroll)).inserted {
                    spots.append((scroll, scroll.contentView.bounds.origin))
                }
                view = now.superview
            }
        }
    }

    func restore() {
        for (scroll, spot) in spots {
            let clip = scroll.contentView
            // Within what there is to scroll now.
            let bounds = clip.constrainBoundsRect(NSRect(origin: spot, size: clip.bounds.size))
            guard bounds.origin != clip.bounds.origin else { continue }
            clip.scroll(to: bounds.origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// The same glide for a task moved by the keys: pictures of the blocks travel
/// from where they were to where the change put them.
@MainActor
final class TaskSlide {
    /// The trailing empty line's key in a lane: no TaskId can look like it.
    private static let tailKey = "\u{0}trailing-line"

    private var stages: [DragStage] = []
    private var sky: NSView?
    private var cards: [NSImageView] = []
    private var landed: (editors: [ColumnTextView], taskIds: Set<String>)?

    func run(
        taskId: String, editors: [ColumnTextView], spring: Spring = Motion.faster.bouncy1, change: () -> Void
    ) {
        run(taskIds: [taskId], editors: editors, spring: spring, change: change)
    }

    /// Runs `change` (which must leave the columns redrawn) and animates it.
    func run(
        taskIds: Set<String>, editors: [ColumnTextView], spring: Spring, change: () -> Void
    ) {
        finish()
        landed = (editors, taskIds)
        guard let root = editors.first?.window?.contentView else { return change() }
        // Nobody's scroll moves for a tick or an undo (owner 2026-12-13).
        let still = ScrollHold(editors)
        defer { still.restore() }
        editors.forEach { $0.rendersAll = true }
        defer { editors.forEach { $0.rendersAll = false } }
        var old: [[String: (frame: NSRect, image: NSImage)]] = []
        var lifted: [String: (image: NSImage, frame: NSRect)] = [:]
        for editor in editors {
            var lane: [String: (NSRect, NSImage)] = [:]
            for block in editor.blocks() {
                guard let rep = editor.bitmapImageRepForCachingDisplay(in: block.frame) else { continue }
                editor.cacheDisplay(in: block.frame, to: rep)
                let image = NSImage(size: block.frame.size)
                image.addRepresentation(rep)
                lane[block.taskId] = (block.frame, image)
                if taskIds.contains(block.taskId) {
                    lifted[block.taskId] = (image, editor.convert(block.frame, to: root))
                }
            }
            // The trailing empty line rides too: no fragment means no block,
            // and under the stage it would blink away (owner 2026-12-16).
            if let tail = editor.trailingEmptyLine(),
               let rep = editor.bitmapImageRepForCachingDisplay(in: tail) {
                editor.cacheDisplay(in: tail, to: rep)
                let image = NSImage(size: tail.size)
                image.addRepresentation(rep)
                lane[Self.tailKey] = (tail, image)
            }
            old.append(lane)
        }

        change()
        still.restore()

        guard !lifted.isEmpty else { return }
        var moves: [(view: NSView, to: NSPoint)] = []
        var flying: [NSImageView] = []
        for (editor, before) in zip(editors, old) {
            let after = editor.blocks()
            // The lane's tail entry is not a block; it must not count here.
            let beforeBlocks = before[Self.tailKey] != nil ? before.count - 1 : before.count
            guard after.contains(where: {
                before[$0.taskId]?.frame.minY != $0.frame.minY || taskIds.contains($0.taskId)
            })
                || after.count != beforeBlocks
            else { continue }
            let top = editor.blocksTop
            let bottom = max(
                after.map(\.frame.maxY).max() ?? top, before.values.map(\.frame.maxY).max() ?? top,
                editor.bounds.height
            )
            let stage = DragStage(frame: NSRect(x: 1, y: top, width: editor.bounds.width - 2, height: bottom - top))
            stage.wantsLayer = true
            editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                stage.layer?.backgroundColor = Palette.contentBG.cgColor
            }
            for block in after {
                if taskIds.contains(block.taskId), let from = lifted[block.taskId] {
                    let card = NSImageView(frame: from.frame)
                    card.image = from.image
                    card.imageScaling = .scaleNone
                    let landing = editor.convert(block.frame, to: root)
                    // It flies as it will land: a ticked box stays ticked.
                    if let rep = editor.bitmapImageRepForCachingDisplay(in: block.frame) {
                        editor.cacheDisplay(in: block.frame, to: rep)
                        let image = NSImage(size: block.frame.size)
                        image.addRepresentation(rep)
                        card.image = image
                    }
                    flying.append(card)
                    moves.append((card, landing.origin))
                    continue
                }
                guard let was = before[block.taskId] else { continue }
                let view = NSImageView(frame: was.frame.offsetBy(dx: -1, dy: -top))
                view.image = was.image
                view.imageScaling = .scaleNone
                stage.addSubview(view)
                moves.append((view, NSPoint(x: -1, y: block.frame.minY - top)))
            }
            // The trailing empty line glides with the rows; the key cannot
            // collide with a TaskId (owner 2026-12-16).
            if let was = before[Self.tailKey], let now = editor.trailingEmptyLine() {
                let view = NSImageView(frame: was.frame.offsetBy(dx: -1, dy: -top))
                view.image = was.image
                view.imageScaling = .scaleNone
                stage.addSubview(view)
                moves.append((view, NSPoint(x: -1, y: now.minY - top)))
            }
            editor.addSubview(stage)
            stages.append(stage)
        }
        let ends = flying.map(\.frame) + moves.compactMap { move in
            flying.contains(where: { $0 === move.view }) ? NSRect(origin: move.to, size: move.view.frame.size) : nil
        }
        let sky = Self.sky(ends, editor: editors.first, in: root)
        flying.forEach { (sky ?? root).addSubview($0) }
        self.sky = sky
        cards = flying
        var left = moves.count
        for move in moves {
            Glide.origin(move.view, to: move.to, spring: spring) { [weak self, weak marker = flying.first] in
                left -= 1
                // A later press has its own pictures by now.
                if left == 0, let self, self.cards.first === marker { self.finish() }
            }
        }
    }

    /// A sheet exactly over the window, for cards that pass under the
    /// columns' headers: they melt at the line. Nil when none goes there,
    /// and then they fly in the window itself.
    private static func sky(_ frames: [NSRect], editor: NSView?, in root: NSView) -> NSView? {
        var view = editor
        while let now = view, !(now is BoardView) { view = now.superview }
        guard let board = view as? BoardView,
              frames.contains(where: { board.convert($0, from: root).minY < board.headerLine })
        else { return nil }
        let sky = Sky(frame: root.bounds)
        sky.upsideDown = root.isFlipped
        sky.wantsLayer = true
        root.addSubview(sky)
        let line = sky.convert(NSPoint(x: 0, y: board.headerLine), from: board).y
        let size = sky.bounds.size, band: CGFloat = 16
        // The layer counts from the top only when the view does.
        let fromTop = sky.layer?.contentsAreFlipped() ?? sky.isFlipped
        let mask = CAGradientLayer()
        mask.frame = fromTop
            ? CGRect(x: 0, y: line, width: size.width, height: max(size.height - line, 1))
            : CGRect(x: 0, y: 0, width: size.width, height: max(line, 1))
        mask.startPoint = CGPoint(x: 0.5, y: fromTop ? 0 : 1)
        mask.endPoint = CGPoint(x: 0.5, y: fromTop ? 1 : 0)
        mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        mask.locations = [0, NSNumber(value: Double(min(band / mask.frame.height, 1)))]
        sky.layer?.mask = mask
        return sky
    }

    private final class Sky: NSView {
        var upsideDown = false
        override var isFlipped: Bool { upsideDown }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private func finish() {
        cards.forEach { $0.removeFromSuperview() }
        if !cards.isEmpty { landed.map { done in done.editors.forEach { $0.connect(done.taskIds) } } }
        cards = []
        sky?.removeFromSuperview()
        sky = nil
        stages.forEach { $0.removeFromSuperview() }
        stages = []
    }
}

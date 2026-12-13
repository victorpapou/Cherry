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
        /// Without the dragged block.
        var blocks: [(block: ColumnTextView.Block, view: NSImageView)]
        /// Where the task would land (Sketch «Drop preview» 6B3EB133).
        let preview: DragStage
    }

    /// The card and the preview, inside the block they stand for: 12 from the
    /// column's sides, 8 above and below the text.
    private static let inset = CGSize(width: Layout.listPadX, height: Layout.rowSpacing / 2 - 8)

    private let store: BoardStore
    private let editors: [(ColumnId, ColumnTextView)]
    private var lanes: [Lane] = []
    private var card = NSView()
    /// Stands over the checkbox; fades in on the lift and out on the landing.
    private var handle = NSView()
    /// The lifted checkbox, giving its place to the handle and taking it back.
    private var box = NSImageView()
    /// The card's fill, rim and shadows, fading the same way.
    private var chrome = NSView()
    private var height: CGFloat = 0
    /// Mouse position inside the card, from its top-left corner.
    private var grab = CGPoint.zero
    private var target: (lane: Int, index: Int)?
    /// Levels under the task above the gap, chosen by pulling sideways (as
    /// layers nest in Figma).
    private var depth = 0
    private var origin: (lane: Int, index: Int) = (0, 0)
    private var rowId = ""
    /// The space tabs: a task dropped on one moves to that space.
    var tabs: SpaceTabs?
    private var tab: (id: String, frame: NSRect)?
    private var source: ColumnId = .backlog

    init(store: BoardStore, editors: [(ColumnId, ColumnTextView)]) {
        self.store = store
        self.editors = editors
    }

    func run(taskId: String, from column: ColumnId, event: NSEvent) {
        guard let window = editors.first?.1.window, let root = window.contentView else { return }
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
            if next.type == .leftMouseUp {
                // Where it was let go counts, even with no move in between.
                follow(next.locationInWindow, root: root)
                break
            }
            if next.type == .keyDown {
                guard next.keyCode == 53 else { continue }
                cancelled = true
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

    // MARK: - Lift

    private func lift(taskId: String, from column: ColumnId, event: NSEvent, root: NSView) -> Bool {
        var lifted: (image: NSImage, frame: NSRect, editor: ColumnTextView)?
        for (laneColumn, editor) in editors {
            let top = editor.blocksTop
            var views: [(ColumnTextView.Block, NSImageView)] = []
            for block in editor.blocks() {
                let isLifted = laneColumn == column && block.taskId == taskId
                if isLifted, let frame = editor.checkboxFrame(of: block.rowId)?.insetBy(dx: -2, dy: -2),
                   let rep = editor.bitmapImageRepForCachingDisplay(in: frame)
                {
                    editor.cacheDisplay(in: frame, to: rep)
                    let picture = NSImage(size: frame.size)
                    picture.addRepresentation(rep)
                    box = NSImageView(frame: frame.offsetBy(dx: -block.frame.minX, dy: -block.frame.minY))
                    box.image = picture
                    box.imageScaling = .scaleNone
                    editor.liftedRow = block.rowId
                    editor.display()
                }
                // Drawn again with its box, or the editor kept showing the
                // hole after a drop back in place.
                defer {
                    if editor.liftedRow != nil {
                        editor.liftedRow = nil
                        editor.needsDisplay = true
                    }
                }
                guard let rep = editor.bitmapImageRepForCachingDisplay(in: block.frame) else { continue }
                editor.cacheDisplay(in: block.frame, to: rep)
                let image = NSImage(size: block.frame.size)
                image.addRepresentation(rep)
                if laneColumn == column, block.taskId == taskId {
                    lifted = (image, block.frame, editor)
                    height = block.frame.height
                    rowId = block.rowId
                    origin = (lanes.count, views.count)
                    continue
                }
                let view = NSImageView(frame: block.frame.offsetBy(dx: -1, dy: -top))
                view.image = image
                view.imageScaling = .scaleNone
                views.append((block, view))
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
            lanes.append(Lane(column: laneColumn, editor: editor, stage: stage, blocks: views, preview: preview))
        }
        guard let lifted else { return false }

        // The card under the mouse.
        let inRoot = lifted.editor.convert(lifted.frame, to: root)
        let mouse = root.convert(event.locationInWindow, from: nil)
        grab = CGPoint(
            x: mouse.x - inRoot.minX,
            y: root.isFlipped ? mouse.y - inRoot.minY : inRoot.maxY - mouse.y
        )
        makeCard(lifted.image, frame: inRoot, in: lifted.editor, root: root)

        // The stages start where the columns are now: its place still open.
        target = origin
        for (index, lane) in lanes.enumerated() {
            let top = lane.editor.blocksTop
            let total = lane.blocks.reduce(height) { $0 + $1.block.frame.height }
            lane.stage.frame = NSRect(
                x: 1, y: top, width: lane.editor.bounds.width - 2,
                height: max(lane.editor.bounds.height - top, total + 40)
            )
            arrange(index, animated: false)
            lane.blocks.forEach { lane.stage.addSubview($0.view) }
            lane.editor.addSubview(lane.stage)
        }
        root.addSubview(card)
        Glide.alpha(chrome, to: 1, law: Motion.faster.eased)
        Glide.alpha(handle, to: 1, law: Motion.faster.eased)
        Glide.alpha(box, to: 0, law: Motion.faster.eased)
        return true
    }

    /// Sketch «Item that being dragged»: radius 12, the window's fill, a 1 pt
    /// rim inside at 10%, three soft shadows, a handle for the checkbox.
    private func makeCard(_ image: NSImage, frame: NSRect, in editor: ColumnTextView, root: NSView) {
        let inset = Self.inset
        card = DragStage(frame: frame.insetBy(dx: inset.width, dy: inset.height))
        card.wantsLayer = true
        card.layer?.masksToBounds = false
        let shape = TaskImages.continuous(card.bounds, Layout.cardRadius).cgPath
        let face = DragStage(frame: card.bounds)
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
            skin.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
            for (y, blur) in [(CGFloat(4), CGFloat(16)), (2, 8), (0, 4)] {
                let shadow = CALayer()
                shadow.frame = self.card.bounds
                shadow.shadowPath = shape
                shadow.shadowColor = NSColor.black.cgColor
                shadow.shadowOpacity = 0.05
                shadow.shadowRadius = blur / 2
                // The card is flipped: a positive offset falls downwards.
                shadow.shadowOffset = CGSize(width: 0, height: y)
                self.chrome.layer?.addSublayer(shadow)
            }
        }
        chrome.layer?.addSublayer(skin)
        let picture = NSImageView(frame: NSRect(
            x: -inset.width, y: -inset.height, width: frame.width, height: frame.height
        ))
        picture.image = image
        picture.imageScaling = .scaleNone
        face.addSubview(picture)

        // Over the task's own checkbox.
        handle = DragHandle(frame: NSRect(
            x: Layout.listInnerPadX + Layout.rowTextGap,
            y: Layout.rowSpacing / 2 + (Typography.taskLineHeight - Layout.checkboxSize) / 2 - inset.height,
            width: Layout.checkboxSize, height: Layout.checkboxSize
        ))
        handle.wantsLayer = true
        handle.alphaValue = 0
        box.frame = box.frame.offsetBy(dx: -inset.width, dy: -inset.height)
        face.addSubview(box)
        face.addSubview(handle)
        card.addSubview(chrome)
        card.addSubview(face)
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
            // It appears where it is; after that it slides.
            if !animated || preview.alphaValue == 0 {
                preview.frame = frame
            } else {
                preview.setFrameSize(frame.size)
                Glide.origin(preview, to: frame.origin)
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
    }

    private func follow(_ mouse: NSPoint, root: NSView) {
        let point = root.convert(mouse, from: nil)
        card.setFrameOrigin(NSPoint(
            x: point.x - grab.x + Self.inset.width,
            y: (root.isFlipped ? point.y - grab.y : point.y + grab.y - height) + Self.inset.height
        ))

        var next: (lane: Int, index: Int)?
        var deep = 0
        tab = tabs?.tab(at: mouse)
        tabs?.highlight(tab?.id)
        for (index, lane) in lanes.enumerated() {
            guard let scroll = lane.editor.enclosingScrollView else { continue }
            let x = scroll.convert(mouse, from: nil).x
            guard tab == nil, x >= 0, x < scroll.bounds.width else { continue }
            // The card's first line decides, against the closed-up column, so
            // the answer does not move when the gap does.
            let y = lane.stage.convert(mouse, from: nil).y - grab.y + min(height, 40) / 2
            var top: CGFloat = 0
            var slot = 0
            for item in lane.blocks {
                if y < top + item.block.frame.height / 2 { break }
                top += item.block.frame.height
                slot += 1
            }
            next = (index, slot)
            // A level starts halfway to its indent.
            let pulled = lane.stage.convert(mouse, from: nil).x + 1 - grab.x
            let most = slot > 0 ? lane.blocks[slot - 1].block.lastDepth + 1 : 0
            deep = min(max(Int(floor(pulled / Layout.nestingStep + 0.5)), 0), most)
        }
        guard next?.lane != target?.lane || next?.index != target?.index || deep != depth else { return }
        depth = deep
        let touched = Set([target?.lane, next?.lane].compactMap { $0 })
        target = next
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
        if let tab, let destination = store.destination(in: tab.id, from: source) {
            drop(into: destination, at: root.convert(tab.frame, from: nil), root: root)
            return
        }
        let place = target ?? origin
        if target == nil {
            depth = 0
            target = origin
            arrange(origin.lane, animated: true)
        }
        let lane = lanes[place.lane]
        let top = lane.blocks.prefix(place.index).reduce(0) { $0 + $1.block.frame.height }
        let landing = lane.stage.convert(
            NSRect(
                x: Self.inset.width - 1 + CGFloat(depth) * Layout.nestingStep, y: top + Self.inset.height,
                width: card.frame.width, height: card.frame.height
            ), to: root
        )
        let move = place == origin && depth == 0
            ? nil
            : Command.place(
                ids: [rowId], to: lane.column,
                before: place.index < lane.blocks.count ? lane.blocks[place.index].block.rowId : nil,
                depth: UInt32(depth)
            )
        Glide.alpha(chrome, to: 0, law: Motion.faster.eased)
        Glide.alpha(handle, to: 0, law: Motion.faster.eased)
        Glide.alpha(lane.preview, to: 0, law: Motion.faster.eased)
        Glide.origin(card, to: landing.origin) {
            if let move {
                do {
                    try self.store.dispatch([move])
                } catch {
                    NSSound.beep()
                    self.store.reloadAll()
                }
            }
            // After the columns have redrawn.
            DispatchQueue.main.async { self.tearDown() }
        }
    }

    /// The card goes into the tab, then the task is moved.
    private func drop(into column: ColumnId, at frame: NSRect, root: NSView) {
        Glide.alpha(card, to: 0, law: Motion.normal.bouncy1)
        Glide.origin(card, to: NSPoint(
            x: frame.midX - card.frame.width / 2, y: frame.midY - card.frame.height / 2
        ), spring: Motion.slow.bouncy1) {
            do {
                try self.store.dispatch([.move(ids: [self.rowId], to: column, after: nil)])
            } catch {
                NSSound.beep()
                self.store.reloadAll()
            }
            DispatchQueue.main.async { self.tearDown() }
        }
    }

    private func tearDown() {
        card.removeFromSuperview()
        lanes.forEach { $0.stage.removeFromSuperview() }
        lanes = []
    }
}

/// The same glide for a task moved by the keys: pictures of the blocks travel
/// from where they were to where the change put them.
@MainActor
final class TaskSlide {
    private var stages: [DragStage] = []
    private var card: NSImageView?

    /// Runs `change` (which must leave the columns redrawn) and animates it.
    func run(
        taskId: String, editors: [ColumnTextView], spring: Spring = Motion.faster.bouncy1, change: () -> Void
    ) {
        finish()
        guard let root = editors.first?.window?.contentView else { return change() }
        var old: [[String: (frame: NSRect, image: NSImage)]] = []
        var lifted: (image: NSImage, frame: NSRect)?
        for editor in editors {
            var lane: [String: (NSRect, NSImage)] = [:]
            for block in editor.blocks() {
                guard let rep = editor.bitmapImageRepForCachingDisplay(in: block.frame) else { continue }
                editor.cacheDisplay(in: block.frame, to: rep)
                let image = NSImage(size: block.frame.size)
                image.addRepresentation(rep)
                lane[block.taskId] = (block.frame, image)
                if block.taskId == taskId { lifted = (image, editor.convert(block.frame, to: root)) }
            }
            old.append(lane)
        }

        change()

        guard let lifted else { return }
        var moves: [(view: NSView, to: NSPoint)] = []
        let flying = NSImageView(frame: lifted.frame)
        flying.image = lifted.image
        flying.imageScaling = .scaleNone
        for (editor, before) in zip(editors, old) {
            let after = editor.blocks()
            guard after.contains(where: { before[$0.taskId]?.frame.minY != $0.frame.minY || $0.taskId == taskId })
                || after.count != before.count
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
                if block.taskId == taskId {
                    let landing = editor.convert(block.frame, to: root)
                    // It flies as it will land: a ticked box stays ticked.
                    if let rep = editor.bitmapImageRepForCachingDisplay(in: block.frame) {
                        editor.cacheDisplay(in: block.frame, to: rep)
                        let image = NSImage(size: block.frame.size)
                        image.addRepresentation(rep)
                        flying.image = image
                    }
                    moves.append((flying, landing.origin))
                    continue
                }
                guard let was = before[block.taskId] else { continue }
                let view = NSImageView(frame: was.frame.offsetBy(dx: -1, dy: -top))
                view.image = was.image
                view.imageScaling = .scaleNone
                stage.addSubview(view)
                moves.append((view, NSPoint(x: -1, y: block.frame.minY - top)))
            }
            editor.addSubview(stage)
            stages.append(stage)
        }
        root.addSubview(flying)
        card = flying
        var left = moves.count
        for move in moves {
            Glide.origin(move.view, to: move.to, spring: spring) { [weak self, weak flying] in
                left -= 1
                // A later press has its own pictures by now.
                if left == 0, let self, self.card === flying { self.finish() }
            }
        }
    }

    private func finish() {
        card?.removeFromSuperview()
        card = nil
        stages.forEach { $0.removeFromSuperview() }
        stages = []
    }
}

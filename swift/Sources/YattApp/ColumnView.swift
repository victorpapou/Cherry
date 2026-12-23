import AppKit
import SwiftUI
import SwiftUI
import Quartz
import YattFFIBindings
import YattUI

/// One board column: the 52 pt header (icon + title) over a vertical scroll
/// view whose document is a single `NSTextView`. One paragraph = one task.
///
/// The text is built only from `Core.snapshot(column)`. Swift never edits the
/// document itself: the translator either lets AppKit change one task's title
/// locally (and schedules a debounced `Rename`) or rejects the edit and sends
/// structural commands to Rust.
final class ColumnView: NSView, NSTextFieldDelegate {
    let column: ColumnId

    /// Tap on a task row — opens the inspector (phase-4 wiring).
    var onTaskTap: ((String) -> Void)? {
        didSet { editor.onTaskTap = onTaskTap }
    }

    private let store: BoardStore
    private var presentation: ColumnPresentation
    private let header = NSView()
    private let headVeil = HeadVeil()
    /// Counted from the string: the header may not be laid out yet.
    private var titleWidth: CGFloat { ceil(titleField.attributedStringValue.size().width) + 1 }
    private static let titleLeft: CGFloat = 48
    /// The room «+» takes at the header's right edge, when it shows there.
    static let plusRoom: CGFloat = 24
    var plusShown = false {
        didSet { if plusShown != oldValue { fadeTitle() } }
    }
    /// A click on the name; the view is where to open the choice of icons.
    var onTitle: ((NSView) -> Void)?
    var onRename: ((String) -> Void)?
    /// A click on the icon while something is ticked.
    var onSweep: (() -> Void)?
    private let badge = DoneBadge()
    private let iconControl = HeaderControl(L10n.Column.sweepDone)
    private let titleControl = HeaderControl(L10n.Column.iconColumn)
    private let pencil = NSImageView()
    private var pencilShown = false
    private let titleFade = CAGradientLayer()
    /// Right click on the header: rename, move, delete the column.
    var headerMenu: NSMenu? {
        get { header.menu }
        set { header.menu = newValue }
    }
    private let scrollView = ColumnScrollView()
    private let footerFade = CAGradientLayer()
    /// The space has a footer: every column ends above it.
    var footer: CGFloat = 0 {
        didSet { needsLayout = true }
    }
    let editor: ColumnTextView
    /// The icon's 16 × 16 container, the same box as the checkbox. The native
    /// SF Symbol inside is centred on the container and may overflow it —
    /// the container is a slot, it does not clip. (Owner 2026-12-12: all
    /// icons are native SF Symbols, no PUA code points.)
    private let iconSlot = NSView()
    private let iconModel = HeaderIconModel()
    private var iconView = NSView()
    private let titleField = designLabel(
        "",
        size: 1,
        lineHeight: 1,
        color: Palette.textSecondary,
        dropsCellPadding: true
    )

    init(column: ColumnId, store: BoardStore) {
        self.column = column
        self.store = store
        self.presentation = column.presentation
        self.editor = ColumnTextView(column: column, store: store)
        super.init(frame: .zero)
        wantsLayer = true

        header.wantsLayer = true
        addSubview(header)

        // One template for every column: the header is built from the
        // presentation only, so icon/title changes never touch layout.
        // Native SF Symbol (tokens.md §2): point size 15 (tokens.md §2),
        // weight regular — из имени shared-стиля «08 Subheadline/1 Default».
        // Цвет — contentTintColor семантическим системным цветом.
        iconModel.symbol = presentation.symbol
        let icon = NSHostingView(rootView: HeaderIcon(model: iconModel))
        icon.safeAreaRegions = []
        iconView = icon
        iconSlot.addSubview(icon)
        header.addSubview(iconSlot)

        titleField.attributedStringValue = NSAttributedString(
            string: presentation.title,
            attributes: [
                .font: NSFont.systemFont(ofSize: Typography.columnTitleSize),
                .foregroundColor: Palette.textSecondary,
                .paragraphStyle: {
                    let p = NSMutableParagraphStyle()
                    p.minimumLineHeight = Typography.columnTitleLineHeight
                    p.maximumLineHeight = Typography.columnTitleLineHeight
                    return p
                }(),
            ]
        )
        titleField.wantsLayer = true
        header.addSubview(titleField)

        pencil.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        pencil.contentTintColor = Palette.textSecondary
        pencil.alphaValue = 0
        header.addSubview(pencil)
        iconControl.onClick = { [weak self] in
            guard let self, !badge.isHidden else { return }
            onSweep?()
        }
        // The icons open by the right button on the sign, and nowhere else.
        iconControl.onRightClick = { [weak self] in
            guard let self else { return }
            onTitle?(iconControl)
        }
        titleControl.onDoubleClick = { [weak self] in self?.editTitle() }
        iconControl.onHover = { [weak self] over in
            guard let self else { return }
            // The arrow only where there is something to sweep; the sign
            // lights either way, as a click opens its picker.
            let live = over && !badge.isHidden
            badge.hovered = live
            showMoveArrow(live)
            iconModel.lit = live
        }
        header.addSubview(iconControl)
        header.addSubview(titleControl)
        iconSlot.wantsLayer = true
        badge.isHidden = true
        header.addSubview(badge)

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = editor
        addSubview(scrollView)
        addSubview(headVeil, positioned: .above, relativeTo: scrollView)
        addSubview(header, positioned: .above, relativeTo: headVeil)
        headVeil.lend(to: scrollView)
        scrollView.onScroll = { [weak self] in self?.headVeil.follow($0) }

        editor.onUpOut = { [weak self] x in
            guard let self else { return }
            editTitle()
            guard let text = titleEdit?.currentEditor() as? NSTextView else { return }
            let y = text.convert(NSPoint(x: 0, y: text.bounds.midY), to: nil).y
            let at = text.characterIndexForInsertion(at: text.convert(NSPoint(x: x, y: y), from: nil))
            text.setSelectedRange(NSRange(location: at, length: 0))
        }
        editor.onTaskTap = { [weak self] id in self?.onTaskTap?(id) }
        editor.apply(rows: store.snapshot(column))
        countDone()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// What is left of a row at the very foot: it darkens there and is never
    /// gone (owner 2026-12-23).
    static let footInk: CGFloat = 0.2

    /// The rows run on under the footer and pale there, not cut off.
    private func fadeFooter() {
        scrollView.automaticallyAdjustsContentInsets = false
        // What stood under the header stays there as its foot moves.
        let clip = scrollView.contentView
        let down = scrollView.scrolledDown
        if scrollView.contentInsets.top != headHeight || scrollView.contentInsets.bottom != footer {
            scrollView.contentInsets = NSEdgeInsets(top: headHeight, left: 0, bottom: footer, right: 0)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: down - headHeight))
            scrollView.reflectScrolledClipView(clip)
        }
        scrollView.wantsLayer = true
        guard footer > 0, scrollView.bounds.height > footer else {
            scrollView.layer?.mask = nil
            return
        }
        let height = scrollView.bounds.height
        // Palest at the very foot, solid a little above the footer's room.
        let pale = NSColor.black.withAlphaComponent(Self.footInk).cgColor
        let low = footer * 0.25, high = footer + 16
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        footerFade.frame = scrollView.bounds
        // The scroll view is flipped: 1 is its foot.
        footerFade.startPoint = CGPoint(x: 0.5, y: 1)
        footerFade.endPoint = CGPoint(x: 0.5, y: 0)
        footerFade.colors = [pale, pale, NSColor.black.cgColor, NSColor.black.cgColor]
        footerFade.locations = [0, NSNumber(value: Double(low / height)), NSNumber(value: Double(high / height)), 1]
        scrollView.layer?.mask = footerFade
        CATransaction.commit()
    }

    /// The name runs as far as the header lets it and melts away before what
    /// stands there: the «+», the pencil. A name that fits is left alone.
    private func fadeTitle() {
        guard bounds.width > 0 else { return }
        let length: CGFloat = 32
        let limit = bounds.width - Layout.columnHeaderPadX - (plusShown ? Self.plusRoom + 4 : 0)
        let room = max(0, limit - Self.titleLeft - (pencilShown ? 18 : 0))
        let width = titleWidth
        let shown = min(width, room)
        let pencilX = Self.titleLeft + shown + 4
        pencil.frame = NSRect(x: pencilX, y: (headRow - 16) / 2, width: 14, height: 16)
        titleControl.frame = NSRect(
            x: Self.titleLeft - 2, y: (headRow - 24) / 2,
            width: shown + 2 + (pencilShown ? 22 : 6), height: 24
        )
        let wide = width + length
        let end = width > room ? room : wide
        let fresh = titleField.layer?.mask !== titleFade
        CATransaction.begin()
        CATransaction.setDisableActions(fresh || window == nil)
        CATransaction.setAnimationDuration(Motion.Time.fast)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        titleFade.startPoint = CGPoint(x: 0, y: 0.5)
        titleFade.endPoint = CGPoint(x: 1, y: 0.5)
        titleFade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        titleFade.locations = [0, NSNumber(value: Double(width / wide)), 1]
        titleFade.frame = CGRect(x: end - wide, y: 0, width: wide, height: Typography.columnTitleLineHeight)
        titleField.layer?.mask = titleFade
        CATransaction.commit()
    }

    func apply(snapshot: [TaskRow]) {
        editor.apply(rows: snapshot)
        countDone()
    }

    /// Counted on the whole column, whatever a search hides.
    private func countDone() {
        let done = store.columns.first { $0.id == column }
        let target = store.columns.contains { $0.done }
        let count = target && done?.done != true ? DoneSweep.pick(store.snapshot(column)).roots.count : 0
        // Ticked ran out under the pointer: the column's icon comes back.
        if count == 0 {
            showMoveArrow(false)
            iconModel.lit = false
            badge.hovered = false
        }
        if count > 0 { badge.count = count }
        let appears = badge.isHidden && count > 0
        badge.isHidden = count == 0
        // A plate under the sign only where a click does something.
        iconControl.fills = count > 0
        iconControl.round = 10
        iconControl.toolTip = count > 0 ? L10n.Column.sweepDone : nil
        if appears {
            badge.alphaValue = 0
            Glide.alpha(badge, to: 1, law: Motion.fast.eased)
        }
        placeBadge()
    }

    /// The name is edited where it stands: Return or a click away keeps it,
    /// Esc puts it back. A field of its own over the label: the label's
    /// paragraph style and mask leave nothing to edit in.
    func editTitle() {
        guard titleEdit == nil else { return }
        let field = NSTextField(string: titleField.stringValue)
        field.font = .systemFont(ofSize: Typography.columnTitleSize)
        field.textColor = Palette.textPrimary
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        // Letter on letter over the label: its left edge, its baseline.
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(
            x: titleField.frame.minX - 2, y: titleField.frame.minY,
            width: max(80, bounds.width - Self.titleLeft - Layout.columnHeaderPadX), height: height
        )
        // The header counts from the bottom: baselines meet measured from the
        // top edges.
        field.frame.origin.y = titleField.frame.maxY - titleField.firstBaselineOffsetFromTop
            + field.firstBaselineOffsetFromTop - height
        header.addSubview(field)
        titleEdit = field
        showTitleParts(false)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func showTitleParts(_ shown: Bool) {
        titleField.isHidden = !shown
        pencil.isHidden = !shown
        titleControl.isHidden = !shown
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = titleEdit else { return }
        titleEdit = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.removeFromSuperview()
        showTitleParts(true)
        if !name.isEmpty, name != titleField.stringValue { onRename?(name) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            titleEdit?.stringValue = titleField.stringValue
        } else if selector == #selector(NSResponder.moveRight(_:)),
                  textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0) {
            // → past the title's end: back to the start of the first task.
            window?.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            return true
        } else if selector == #selector(NSResponder.moveDown(_:)) {
            let x = textView.window?.convertFromScreen(
                textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
            ).minX ?? 0
            window?.makeFirstResponder(editor)
            let inside = editor.convert(NSPoint(x: x, y: 0), from: nil)
            editor.setSelectedRange(NSRange(location: editor.characterIndexForInsertion(
                at: NSPoint(x: inside.x, y: editor.textContainerOrigin.y + 8)
            ), length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            return true
        } else if selector != #selector(NSResponder.insertNewline(_:)) {
            return false
        }
        window?.makeFirstResponder(editor)
        return true
    }

    private(set) var titleEdit: NSTextField?

    /// An icon under the pointer in the picker, tried on; `nil` takes it off.
    /// The column's name or sign changed.
    func restyle() {
        presentation = column.presentation
        iconModel.show(presentation.symbol)
        let title = NSMutableAttributedString(attributedString: titleField.attributedStringValue)
        title.mutableString.setString(presentation.title)
        titleField.attributedStringValue = title
        needsLayout = true
        fadeTitle()
        countDone()
    }

    func preview(_ name: String?) {
        iconModel.show(name ?? presentation.symbol)
    }

    private var showsMoveArrow = false

    /// Under the pointer the icon becomes an arrow towards «Готово».
    private func showMoveArrow(_ shows: Bool) {
        guard shows != showsMoveArrow else { return }
        showsMoveArrow = shows
        let ids = store.columns.map(\.id)
        let done = store.columns.first { $0.done }?.id
        let left = done.flatMap { ids.firstIndex(of: $0) }.map { $0 < ids.firstIndex(of: column) ?? 0 } ?? false
        let name = !shows ? presentation.symbol : left ? "chevron.backward.2" : "chevron.forward.2"
        iconModel.show(name)
    }

    /// The chip sits on the icon's top right corner, growing leftwards, and
    /// the icon is cut out around it.
    private func placeBadge() {
        guard !badge.isHidden else {
            iconSlot.layer?.mask = nil
            return
        }
        let size = badge.size
        badge.frame = NSRect(
            x: iconSlot.frame.maxX + 9 - size.width, y: iconSlot.frame.maxY + 8 - size.height,
            width: size.width, height: size.height
        )
        let hole = badge.frame.insetBy(dx: -1.5, dy: -1.5)
            .offsetBy(dx: -iconSlot.frame.minX, dy: -iconSlot.frame.minY)
        let path = CGMutablePath()
        path.addRect(iconSlot.bounds.insetBy(dx: -20, dy: -20))
        path.addPath(TaskImages.continuous(hole, hole.height / 2).cgPath)
        let mask = CAShapeLayer()
        mask.path = path
        mask.fillRule = .evenOdd
        iconSlot.layer?.mask = mask
    }

    func flushPendingEdits() {
        editor.flushPendingRename()
    }

    /// The header's row, taller while it stands in the bar's.
    var headRow = Layout.columnHeaderHeight {
        didSet { if headRow != oldValue { needsLayout = true } }
    }

    /// From the column's top to the header's foot: the rows scroll away under
    /// all of it.
    var headHeight = Layout.columnHeaderHeight {
        didSet { if headHeight != oldValue { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 0, y: headHeight - headRow, width: bounds.width, height: headRow)
        headVeil.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headHeight)
        scrollView.frame = bounds
        fadeFooter()
        headVeil.follow(scrollView.scrolledDown)

        // The mock's 16 × 16 icon container, for every column — the same box
        // as the checkbox (owner 2026-12-11). The symbol image is centred on
        // it and may overflow it: the container is a slot, not a clip
        // (owner 2026-12-11: «иконка не должна быть обрезана контейнером,
        // быть центрирована»).
        let iconSize = Layout.columnIconBox
        iconSlot.frame = CGRect(
            x: Layout.columnHeaderPadX,
            y: (headRow - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        iconView.frame = iconSlot.bounds.insetBy(dx: -8, dy: -8)
        // The icon's ink centre is the header centre; lift the title by the
        // one shared token so its ink lands on the same centre line.
        titleField.frame = CGRect(
            x: Layout.columnHeaderPadX + iconSize + Layout.iconTextGap,
            y: (headRow - Typography.columnTitleLineHeight) / 2
                + Typography.columnTitleInkLift,
            width: titleWidth,
            height: Typography.columnTitleLineHeight
        )
        iconControl.frame = iconSlot.frame.insetBy(dx: -7, dy: -7)
        placeBadge()
        fadeTitle()

        let viewport = scrollView.contentView.bounds.size
        editor.updateSize(width: viewport.width, viewportHeight: viewport.height - footer - headHeight)
        if let place, window != nil, viewport.width > 0, viewport.height > headHeight + footer {
            self.place = nil
            editor.go(to: place)
        }
    }

    /// Where a column built anew goes with its first layout.
    var place: ColumnTextView.Place? { didSet { if place != nil { needsLayout = true } } }
}

/// Attributes that carry task identity through the text system. The paragraph
/// attributes are in UTF-16 ranges; identity is the Rust `TaskId` (owner rule,
/// 2026-12-12: SectionId changes on cross-column moves and their undo, TaskId
/// survives — long-lived references must be TaskId-based).
extension NSAttributedString.Key {
    static let yattTaskId = NSAttributedString.Key("cherry.taskId")
    static let yattDepth = NSAttributedString.Key("cherry.depth")
}

/// Sketch центрирует глифы в строке: baseline = top + (lh − (asc − desc)) / 2
/// + asc (правило синхронизации визуала §4). TextKit 2 при фиксированной
/// `lineHeight` прижимает текст к низу строки; `.baselineOffset` центрирует,
/// но ломает межстрочный интервал, поэтому сдвигаем отрисовку фрагмента
/// целиком: геометрия строк, переносы и интервалы не меняются.
final class CenteredTextLayoutFragment: NSTextLayoutFragment {
    /// The column whose marks (the note, the agent) follow this line: drawn
    /// with the words, on the same surface, they cannot slide apart.
    weak var marked: ColumnTextView?

    /// Room past the last letter for the marks.
    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(CGRect(
            x: 0, y: -4, width: layoutFragmentFrame.width + 60, height: layoutFragmentFrame.height + 8
        ))
    }

    override func draw(at renderingOrigin: CGPoint, in context: CGContext) {
        // Shift by where TextKit actually put the baseline, not by a formula
        // of what it should have done: the formula left the text ~0.7 pt
        // below the Sketch position (owner 2026-12-12, TextCenteringTests).
        var font = NSFont.systemFont(ofSize: Typography.taskSize)
        var lineHeight = Typography.taskLineHeight
        // A task page's title has its own font and line height.
        if let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0 {
            if let own = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont { font = own }
            if let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
               style.maximumLineHeight > 0
            {
                lineHeight = style.maximumLineHeight
            }
        }
        var shift: CGFloat = 0
        if let line = textLineFragments.first {
            let actual = line.typographicBounds.minY + line.glyphOrigin.y
            // Cap height centred on the line (and so on the checkbox): the
            // ascender/descender box rule put the caps ~0.4 pt low.
            let wanted = line.typographicBounds.minY
                + lineHeight / 2 + font.capHeight / 2
            shift = actual - wanted
        }
        // No font smoothing: with it AppKit thickens the stems and regular
        // text reads as medium (owner 2026-12-12: «текст жирнее»).
        context.saveGState()
        context.setShouldSmoothFonts(false)
        // The view is flipped: a smaller y draws higher. The tab's name rides
        // 1 pt above the geometric centre — every task line gets the same
        // bottom compensation (owner 2026-12-13: «без флага, делай везде»).
        super.draw(
            at: CGPoint(x: renderingOrigin.x, y: renderingOrigin.y - shift - 1),
            in: context
        )
        context.restoreGState()
        // TextKit draws on the main thread.
        nonisolated(unsafe) let (fragment, canvas) = (self, context)
        MainActor.assumeIsolated {
            fragment.marked?.drawMarks(of: fragment, at: renderingOrigin, in: canvas)
        }
    }
}

/// The column text editor. A native `NSTextView` backed by TextKit 2; the
/// only custom drawing is the per-paragraph checkbox and subtask tree line,
/// which AppKit has no control for (they are part of a text line, not a view).
/// The column itself never scrolls sideways (the text wraps to its width),
/// but a plain `NSScrollView` swallows horizontal wheel deltas: a sideways
/// gesture is handed up to the board.
extension NSScrollView {
    /// How far the content has gone up from where it rests.
    var scrolledDown: CGFloat { contentView.bounds.minY + contentInsets.top }
}

/// Under a column's header and the archive page's bar, over what scrolls
/// there. Lent to a scroll view it draws nothing itself: the system lays its
/// own scroll edge there, the same on both pages (owner 2026-12-23). The
/// blur below is for the archive's window, on glass, and for a system
/// without that edge.
// CUSTOM-VIEW: the system's edge has no public switch for a row of columns.
final class HeadVeil: NSView {
    /// Set by eye and by pixel against the system's bar: words go out under it
    /// while colours stay, hence the saturation.
    static let radius: CGFloat = 3
    static let saturation: CGFloat = 2
    /// Of the board's own colour over the blur; with no blur, all of it.
    static let cover: CGFloat = 0.8
    /// On glass it lays no colour, only the blur: what is under it pales by
    /// itself (`SoftScrollView.veiledTop`).
    private let clear: Bool

    /// The line at the head's foot: none at rest, it comes with the first
    /// points of the scroll (owner 2026-12-23).
    private let line = HeadLine()

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    /// How far what lies under the head is scrolled.
    func follow(_ down: CGFloat) {
        line.alphaValue = min(1, max(0, down / Layout.toolbarSpacing))
    }

    init(clear: Bool = false) {
        self.clear = clear
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        if !clear {
            line.alphaValue = 0
            addSubview(line)
        }
        // `CAFilter` is private: without it the header is simply opaque.
        if let blur = Self.filter("gaussianBlur", "inputRadius", Self.radius),
           let colour = Self.filter("colorSaturate", "inputAmount", Self.saturation) {
            // Over bare glass the saturation glows along a cover's edge.
            layer?.backgroundFilters = clear ? [blur] : [blur, colour]
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func filter(_ type: String, _ key: String, _ value: CGFloat) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let kind = NSClassFromString("CAFilter") as? NSObject.Type, kind.responds(to: make),
              let made = kind.perform(make, with: type)?.takeUnretainedValue() as? NSObject else { return nil }
        made.setValue(value, forKey: key)
        return made
    }

    // MARK: The system's edge

    /// The edge's colour: the page's, so in the dark it never turns grey.
    static let tint = Palette.contentBG
    private weak var lentTo: NSScrollView?
    private weak var named: NSView?
    private let group = "cherry.head." + UUID().uuidString

    private typealias Lend = @convention(c) (NSObject, Selector, NSObject, Int) -> Void
    private typealias Style = @convention(c) (NSObject, Selector, Int, Int) -> Void
    private static let lend = NSSelectorFromString("registerPocketContainer:onEdge:")
    private static let takeBack = NSSelectorFromString("unregisterPocketContainer:onEdge:")
    private static let style = NSSelectorFromString("setScrollPocketStyle:onEdge:")
    private static let colour = NSSelectorFromString("_setPocketColor:forEdge:")
    private static let groupName = NSSelectorFromString("setBackdropGroupName:")
    private static let line = NSSelectorFromString("setAllowsSeparator:")
    private typealias Switch = @convention(c) (NSObject, Selector, Bool) -> Void

    /// The system draws its edge at the top of `scroll` where this view stands.
    func lend(to scroll: NSScrollView) {
        guard lentTo == nil, [Self.lend, Self.takeBack, Self.style, Self.colour].allSatisfy(scroll.responds) else { return }
        lentTo = scroll
        unsafeBitCast(scroll.method(for: Self.style), to: Style.self)(scroll, Self.style, 2, 0)
        unsafeBitCast(scroll.method(for: Self.colour), to: Lend.self)(scroll, Self.colour, Self.tint, 0)
        unsafeBitCast(scroll.method(for: Self.lend), to: Lend.self)(scroll, Self.lend, self, 0)
        layer?.backgroundFilters = nil
        needsDisplay = true
        needsLayout = true
    }

    func takeBack() {
        guard let scroll = lentTo else { return }
        unsafeBitCast(scroll.method(for: Self.takeBack), to: Lend.self)(scroll, Self.takeBack, self, 0)
        lentTo = nil
        named = nil
    }

    /// The window's edges share one picture of what is under them, and it is
    /// the first column's: each has its own.
    func ownPicture() {
        guard let pocket = lentTo?.subviews.first(where: { String(describing: type(of: $0)) == "NSScrollPocket" }),
              pocket !== named, pocket.responds(to: Self.groupName) else { return }
        pocket.perform(Self.groupName, with: group)
        // The board's own line stands there already.
        if pocket.responds(to: Self.line) {
            unsafeBitCast(pocket.method(for: Self.line), to: Switch.self)(pocket, Self.line, false)
        }
        named = pocket
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: bounds.height - Layout.divider, width: bounds.width, height: Layout.divider)
        // The system makes its edge after our own layout.
        DispatchQueue.main.async { [weak self] in self?.ownPicture() }
    }

    override func updateLayer() {
        guard !clear else { return }
        guard lentTo == nil else {
            layer?.backgroundColor = nil
            return
        }
        let blurs = layer?.backgroundFilters?.isEmpty == false
        layer?.backgroundColor = Palette.contentBG.withAlphaComponent(blurs ? Self.cover : 1).cgColor
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
}

// CUSTOM-VIEW: a hairline; AppKit's separator box has its own height.
private final class HeadLine: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Palette.divider.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ColumnScrollView: NSScrollView {
    /// How far down it is scrolled, at every move.
    var onScroll: ((CGFloat) -> Void)?

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        onScroll?(scrolledDown)
    }

    /// The way the gesture set off; its whole run and momentum keep to it,
    /// so a wobble of the finger does not slide the board (owner 2026-12-13).
    private var sideways: Bool?
    private var travel = CGSize.zero

    override func scrollWheel(with event: NSEvent) {
        // The board hears the fingers land and leave, whichever way they go:
        // its rubber band and the swipe past an end need both.
        let edge = !event.phase.intersection([.began, .ended, .cancelled]).isEmpty
        var view = superview
        while let now = view, !(now is SwipeScrollView) { view = now.superview }
        defer { if edge, sideways != true { view?.scrollWheel(with: Self.still(event)) } }
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            sideways = nil
            travel = .zero
        }
        // A mouse wheel has no gesture: each notch speaks for itself.
        let free = event.phase.isEmpty && event.momentumPhase.isEmpty
        if free {
            sideways = dx > dy
        } else if sideways == nil {
            // The first grain of a gesture points anywhere: judge it by a few
            // points of way, and sideways only when plainly so.
            travel.width += dx
            travel.height += dy
            if travel.width + travel.height >= 6 { sideways = travel.width > travel.height * 2 }
        }
        if sideways == true {
            nextResponder?.scrollWheel(with: event)
            return
        }
        // Undecided: nothing stirs yet, so a sideways swipe never nudges it.
        if sideways == nil, !free, event.momentumPhase.isEmpty,
           event.phase.intersection([.began, .ended, .cancelled]).isEmpty { return }
        // Vertical: nothing sideways goes on up to the board.
        guard dx > 0, let copy = event.cgEvent?.copy() else { return super.scrollWheel(with: event) }
        for field: CGEventField in [
            .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
        ] {
            copy.setIntegerValueField(field, value: 0)
        }
        super.scrollWheel(with: NSEvent(cgEvent: copy) ?? event)
    }

    /// The same event, moving nothing.
    private static func still(_ event: NSEvent) -> NSEvent {
        guard let copy = event.cgEvent?.copy() else { return event }
        for field: CGEventField in [
            .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
            .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
        ] {
            copy.setIntegerValueField(field, value: 0)
        }
        return NSEvent(cgEvent: copy) ?? event
    }
}

/// Paints the checkboxes, tree lines, images and placeholder ABOVE the
/// text view's own sublayers: TextKit 2 draws the selection highlight in a
/// view over `NSTextView.draw(_:)`, so decorations painted there vanished
/// under a selection (owner bug 2026-12-12). Takes no clicks.
private final class DecorationOverlay: NSView {
    weak var owner: ColumnTextView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let owner, let context = NSGraphicsContext.current?.cgContext else { return }
        owner.paintDecorations(in: dirtyRect, context: context)
        owner.setNeedsGlass()
    }
}

final class ColumnTextView: NSTextView, NSTextViewDelegate, NSTextLayoutManagerDelegate, PointerZones {
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        UpdateLock.allowsEdit() && super.shouldChangeText(in: range, replacementString: replacementString)
    }

    /// The column shown; in page mode, the column that holds the task.
    private(set) var column: ColumnId
    let store: BoardStore
    private var translator: EditTranslator
    /// Page mode (the inspector): this task's title as the first line, the
    /// note's room under it, then the «Подзадачи» block (owner 2026-12-22). `nil` for a board column.
    let pageTaskId: String?
    var isPage: Bool { pageTaskId != nil }

    /// Last snapshot shown in this column, in paragraph order.
    var rows: [TaskRow] = []
    /// UTF-16 offset of every paragraph start, including the virtual Backlog
    /// placeholder line when it is present.
    private var paragraphStarts: [Int] = [0]

    private var isApplyingSnapshot = false
    /// Task being typed in (TaskId — survives dispatches that recreate the
    /// section, e.g. Toggle with auto-move or an undo of a cross-column move)
    /// and the live title to commit as a debounced `Rename`.
    private var pendingRename: (taskId: String, title: String)?
    private var renameTimer: Timer?
    /// Task edited locally between `shouldChangeTextIn` and `textDidChange`
    /// (TaskId, same owner rule as `pendingRename`).
    private var lastLocalTaskID: String?

    /// Page mode: Esc goes back to the board.
    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        // In the panel Esc drops the pick first, then leaves the page.
        if isPage, picksRows { return toggleBlockSelection() }
        if isPage { onEscape?(); return }
        if !BlockClipboard.cut.isEmpty {
            BlockClipboard.clear()
            needsDisplay = true
        }
        toggleBlockSelection()
    }

    func titleRange(_ index: Int) -> NSRange? {
        let paragraph = index + firstRowParagraph
        guard rows.indices.contains(index), paragraph < paragraphStarts.count else { return nil }
        return NSRange(location: paragraphStarts[paragraph], length: (rows[index].title as NSString).length)
    }

    func isPicked(_ index: Int) -> Bool {
        // The page's own task is its title, never a block of the list.
        guard rows.indices.contains(index), !(isPage && index == 0) else { return false }
        return BlockPick.ids.contains(rows[index].taskId)
            || picksText && paragraphIsSelected(index + firstRowParagraph)
    }

    var caretRow: Int? {
        let index = paragraphIndex(atOffset: selectedRange().location) - firstRowParagraph
        return rows.indices.contains(index) ? index : nil
    }

    func deletePicked() {
        flushPendingRename()
        let first = pickedRoots.first.flatMap { top in rows.firstIndex { $0.id == top.id } }
        let editors = BlockPick.ids.isEmpty ? [self] : peers?() ?? [self]
        // The deepest first: a task alone would leave its subtasks behind.
        let ids = editors.flatMap { editor in
            editor.pickedRoots.flatMap { root -> [String] in
                guard let start = editor.rows.firstIndex(where: { $0.id == root.id }) else { return [] }
                return editor.rows[start..<editor.subtreeEnd(start)].reversed().map(\.id)
            }
        }
        guard !ids.isEmpty else { return }
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        do {
            try store.dispatch([.delete(ids: ids)])
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
        apply(rows: fetchRows())
        clearPick()
        if let first, let range = titleRange(max(first - 1, 0)) { setCaret(NSMaxRange(range)) }
    }

    /// With nothing selected, ⌘C takes the task under the caret.
    var copiesCaretTask: Bool {
        !isPage && !picksRows && selectedRange().length == 0 && caretRow != nil
    }

    override func copy(_ sender: Any?) {
        if copiesCaretTask, let at = caretRow {
            flushPendingRename()
            let root = rows[at]
            let lines = rows[at..<subtreeEnd(at)].map { DragOut.line($0, under: root) }
            Clipboard.board.clearContents()
            Clipboard.board.setString(lines.joined(separator: "\n"), forType: .string)
            return
        }
        guard picksRows else { return super.copy(sender) }
        flushPendingRename()
        copyPicked(cut: false)
    }

    override func cut(_ sender: Any?) {
        guard picksRows else { return super.cut(sender) }
        flushPendingRename()
        copyPicked(cut: true)
    }

    /// Page mode: the note stands between the title and the subtasks, so
    /// ↓ leaves the title for it and ↑ leaves the first subtask for it.
    var onMoveDownPastEnd: ((_ x: CGFloat) -> Void)?
    var onMoveUpIntoNote: ((_ x: CGFloat) -> Void)?

    override func moveDown(_ sender: Any?) {
        if isPage, caretRow == 0, caretOnEdgeLine(row: 0, last: true), let leave = onMoveDownPastEnd {
            leave(caretWindowX)
            return
        }
        super.moveDown(sender)
    }

    override func moveUp(_ sender: Any?) {
        if isPage, caretRow == 1, caretOnEdgeLine(row: 1, last: false), let leave = onMoveUpIntoNote {
            leave(caretWindowX)
            return
        }
        super.moveUp(sender)
    }

    /// The caret is on the first (or last) drawn line of a row's words.
    private func caretOnEdgeLine(row: Int, last: Bool) -> Bool {
        guard selectedRange().length == 0, let words = titleRange(row) else { return false }
        let edge = NSRange(location: last ? NSMaxRange(words) : words.location, length: 0)
        let here = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        return abs(here.minY - firstRect(forCharacterRange: edge, actualRange: nil).minY) < 5
    }

    /// The caret under `windowX` on the first line of the page's first subtask.
    func placeCaretInFirstSubtask(windowX: CGFloat) {
        guard let window, let words = titleRange(1) else { return }
        let start = NSRange(location: words.location, length: 0)
        let line = window.convertFromScreen(firstRect(forCharacterRange: start, actualRange: nil))
        let point = convert(NSPoint(x: windowX, y: line.midY), from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
    }

    /// Set by the board: animates several ticked tasks at once.
    var onTickMany: ((Set<String>, () -> Void) -> Void)?

    private func tickPicked(_ done: Bool) {
        let editors = BlockPick.ids.isEmpty ? [self] : peers?() ?? [self]
        // From the bottom up: subtasks before the parent that takes them
        // along, and «Готово» receives the tasks in their own order.
        let picked = editors.reversed().flatMap { editor in
            editor.rows.indices.reversed().filter { editor.isPicked($0) }.map { editor.rows[$0] }
        }.filter { $0.done != done }
        guard !picked.isEmpty else { return }
        var failed = false
        let toggle = { [store] in
            do { try store.dispatch(picked.map { .toggle(id: $0.id) }) } catch { failed = true }
        }
        if let onTickMany {
            onTickMany(Set(picked.map(\.taskId)), toggle)
        } else {
            toggle()
        }
        if failed {
            NSSound.beep()
            store.reloadAll()
        }
    }

    /// Where a task stood in the columns it has left, by its neighbours, so
    /// that sending it back puts it where it was (owner 2026-12-12).
    private static var leftPlaces: [String: [ColumnId: (previous: String?, next: String?)]] = [:]

    /// Animates a move made by the keys; set by the board.
    var onSlide: ((String, () -> Void) -> Void)?
    /// The same for a tick by the mouse, on a softer spring: it may cross the
    /// whole board.
    var onTick: ((String, () -> Void) -> Void)?

    private func slide(_ taskId: String, _ change: () -> Void) {
        if let onSlide { onSlide(taskId, change) } else { change() }
    }

    /// Moves the whole task under the caret to `target`: back to its old
    /// place there if it has one, else to the end.
    private func performTransfer(to target: ColumnId, taskId: String) {
        let rootOf = { (list: [TaskRow]) in list.filter { $0.depth == 0 } }
        let here = rootOf(rows)
        guard let index = rows.firstIndex(where: { $0.taskId == taskId }),
              let root = rows[...index].last(where: { $0.depth == 0 }),
              let place = here.firstIndex(where: { $0.taskId == root.taskId })
        else { return }
        Self.leftPlaces[root.taskId, default: [:]][column] = (
            place > 0 ? here[place - 1].taskId : nil,
            place + 1 < here.count ? here[place + 1].taskId : nil
        )

        let there = rootOf(store.visibleSnapshot(target))
        var before: String?
        if let left = Self.leftPlaces[root.taskId]?[target] {
            if let next = there.first(where: { $0.taskId == left.next }) {
                before = next.id
            } else if let previous = there.firstIndex(where: { $0.taskId == left.previous }) {
                before = previous + 1 < there.count ? there[previous + 1].id : nil
            }
        }
        slide(root.taskId) {
            do {
                try store.dispatch([.place(id: root.id, to: target, parent: nil, before: before)])
            } catch {
                NSSound.beep()
                store.reloadAll()
                return
            }
            boardView?.focusTask(taskId: taskId, in: target)
        }
    }

    // MARK: - ⌥ hover

    /// With ⌥ held, the task under the mouse shows what a click will open
    /// (owner 2026-12-12): a soft fill on hover, a stronger one pressed.
    private(set) var commandHover: (row: Int, pressed: Bool)? {
        didSet {
            if oldValue?.row != commandHover?.row || oldValue?.pressed != commandHover?.pressed {
                showCommandHover()
            }
        }
    }
    private var flagsMonitor: Any?

    /// The task's area: its text and pictures, inside the column's margins.
    func rowArea(_ index: Int) -> NSRect? {
        let paragraph = index + firstRowParagraph
        guard rows.indices.contains(index), paragraph < paragraphStarts.count,
              let manager = textLayoutManager, let content = manager.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: paragraphStarts[paragraph]),
              let fragment = manager.textLayoutFragment(for: location)
        else { return nil }
        let textHeight = fragment.textHeight
        let left = Layout.listPadX + CGFloat(rows[index].depth) * Layout.nestingStep
        return NSRect(
            x: left,
            y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY - 8,
            width: bounds.width - Layout.listPadX - left,
            height: textHeight + TaskImages.blockHeight(rows[index].images) + 16
        )
    }

    /// The plate of the Backlog's «new task» line, which is not a row yet.
    var placeholderArea: NSRect {
        NSRect(x: Layout.listPadX, y: textContainerOrigin.y - 8,
               width: bounds.width - 2 * Layout.listPadX, height: Typography.taskLineHeight + 16)
    }

    private func row(at point: NSPoint) -> Int? {
        rows.indices.first { rowArea($0)?.contains(point) == true }
    }

    /// What is in view clear of the column's header.
    var openRect: NSRect {
        var seen = visibleRect
        guard !isPage, let scroll = enclosingScrollView else { return seen }
        let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
        let cut = max(0, top - seen.minY)
        seen.origin.y += cut
        seen.size.height = max(0, seen.height - cut)
        return seen
    }

    func updateCommandHover(command: Bool, at point: NSPoint) {
        guard !isPage, command, openRect.contains(point), let index = row(at: point) else {
            commandHover = nil
            return
        }
        commandHover = (index, false)
    }

    private func updateCommandHover(flags: NSEvent.ModifierFlags) {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateCommandHover(command: flags.contains(.option) && window.isKeyWindow, at: point)
        // ⌥ pressed or let go over a row, the pointer still.
        if window.isKeyWindow, openRect.contains(point) {
            (flags.contains(.option) ? NSCursor.arrow : NSCursor.iBeam).set()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.userInfo?["command"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: ["command": true]
        ))
    }

    /// The picture under the pointer, and how far each has come up.
    private(set) var hoveredPicture: String?
    private var pictureLift: [String: CGFloat] = [:]

    func hoverPicture(_ path: String?) {
        guard path != hoveredPicture else { return }
        for (id, to) in [(hoveredPicture, CGFloat(0)), (path, 1)] {
            guard let id else { continue }
            Glide.value(self, "pic-\(id)", from: pictureLift[id] ?? 0, to: to, law: Motion.fast.eased) { [weak self] value in
                self?.pictureLift[id] = value
                self?.overlay?.needsDisplay = true
                self?.placeGlass()
            }
        }
        hoveredPicture = path
    }

    private var hoveredNote: String?
    var noteFold: [String: CGFloat] = [:]

    private func hoverNote(_ id: String?) {
        guard id != hoveredNote else { return }
        for (note, to) in [(hoveredNote, CGFloat(0)), (id, 1)] {
            guard let note else { continue }
            Glide.value(self, "note-\(note)", from: noteFold[note] ?? 0, to: to, law: Motion.fast.eased) { [weak self] value in
                self?.noteFold[note] = value
                self?.redrawMarks()
            }
        }
        hoveredNote = id
    }

    /// The pointer over the header: the rows under it hear nothing.
    private func isVeiled(_ event: NSEvent) -> Bool {
        !isPage && !openRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        if isVeiled(event) {
            commandHover = nil
            hoverPicture(nil)
            hoverNote(nil)
            return
        }
        super.mouseMoved(with: event)
        let picture = pictureSet(at: convert(event.locationInWindow, from: nil))
        hoverPicture(picture.map { $0.paths[$0.index] })
        let point = convert(event.locationInWindow, from: nil)
        hoverNote(row(at: point).flatMap { noteZone($0)?.contains(point) == true ? rows[$0].taskId : nil })
        updateCommandHover(flags: event.modifierFlags)
        pointAtCheckbox(event)
    }

    // Not to AppKit: it answers ⌥ with the crosshair.
    override func flagsChanged(with event: NSEvent) { nextResponder?.flagsChanged(with: event) }

    override func cursorUpdate(with event: NSEvent) {
        if isVeiled(event) { return NSCursor.arrow.set() }
        super.cursorUpdate(with: event)
        pointAtCheckbox(event)
    }

    private func pointAtCheckbox(_ event: NSEvent) {
        pointer(at: event.locationInWindow, flags: event.modifierFlags)?.set()
    }

    func pointer(at windowPoint: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? {
        let point = convert(windowPoint, from: nil)
        let badged = row(at: point).flatMap(noteZone)?.contains(point) == true
        if checkboxRow(at: point) != nil || pictureSet(at: point) != nil || badged {
            return .pointingHand
        }
        // ⌥ picks up the task, not the text.
        return flags.contains(.option) ? .arrow : nil
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        commandHover = nil
        hoverPicture(nil)
        hoverNote(nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        // The plates of a selection turn grey with the window.
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(keyChanged), name: name, object: window) }
        }
        guard window != nil, !isPage else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.updateCommandHover(flags: event.modifierFlags) }
            return event
        }
    }

    @objc private func keyChanged() { needsDisplay = true }

    /// A view of its own under the text: what the text view draws itself is
    /// clipped to its text container, which cut the fill's sides.
    private var highlight: RowHighlight?

    private func showCommandHover() {
        syncTreeStates()
        guard let hover = commandHover, let area = rowArea(hover.row) else {
            dismissHighlight()
            return
        }
        // Another task: the old fill fades where it was, a new one fades in.
        if highlight?.row != hover.row {
            dismissHighlight()
            let fresh = RowHighlight(frame: area)
            fresh.row = hover.row
            fresh.alphaValue = 0
            addSubview(fresh, positioned: .below, relativeTo: nil)
            highlight = fresh
        }
        guard let highlight else { return }
        highlight.frame = area
        Glide.alpha(highlight, to: 1)
        Glide.value(
            highlight, "press", from: highlight.pressure, to: hover.pressed ? 1 : 0, law: Motion.normal.bouncy1
        ) { highlight.pressure = $0 }
    }

    private func dismissHighlight() {
        guard let old = highlight else { return }
        highlight = nil
        Glide.alpha(old, to: 0) { old.removeFromSuperview() }
    }

    /// A task was pulled by its checkbox or pictures: the board takes over.
    /// A page's subtask asked for its own note, by task id.
    var onOpenRow: ((String) -> Void)?
    var onDragTask: ((String, NSEvent) -> Void)?
    /// ↑ on the first line: the caret leaves for the title, at this window x.
    var onUpOut: ((CGFloat) -> Void)?
    /// Focus mode: all but the first unfinished task is dimmed.
    var focusOne = false { didSet { if oldValue != focusOne { needsDisplay = true; redrawDecorations() } } }
    /// The board's editors, this one among them.
    var peers: (() -> [ColumnTextView])?

    /// A top-level task with its subtasks, as one piece of the column.
    struct Block {
        let taskId: String
        let rowId: String
        /// In the editor's coordinates; neighbours touch.
        var frame: NSRect
        /// Of its last row: how deep a task dropped under it may go.
        var lastDepth = 0
    }

    /// The row on the drag card, drawn without its checkbox.
    var liftedRow: String? { didSet { syncOpenCard(animated: false) } }
    var openCard: OpenTaskCard?
    /// Set while the rows are pictured to be dragged: their connectors are
    /// drawn live over the pictures instead.
    var blockEnds: (Int, Int)?
    var litBranches: Set<String> = []
    var hiddenBranches: [String: CGFloat] = [:]
    var drawnBranches: [String: CGFloat] = [:]
    func redrawDecorations() {
        overlay?.needsDisplay = true
        redrawMarks()
        if !orbits.isEmpty { DispatchQueue.main.async { [weak self] in self?.syncOrbits() } }
    }
    @objc private func agentMoved() {
        // Those still read keep running: a new touch must not start them over.
        for id in Array(shimmers.keys) where !AgentPresence.shows(id) { unshimmer(id) }
        for (id, sign) in signs where !AgentPresence.shows(id) {
            sign.removeFromSuperlayer()
            signs[id] = nil
        }
        syncOrbits()
        redrawDecorations()
    }

    /// Note sheets circling an agent's sign, by task.
    private var orbits: [String: NoteOrbit] = [:]

    private func wantsOrbit(_ index: Int) -> Bool {
        rows[index].hasNote && AgentPresence.shows(rows[index].taskId) && !noteFlying.contains(rows[index].taskId)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func syncOrbits() {
        // A task or its note gone: its sheet goes at once.
        for (id, view) in orbits where !rows.contains(where: { $0.taskId == id && $0.hasNote }) {
            view.removeFromSuperview()
            orbits[id] = nil
        }
        guard let overlay, window != nil else { return }
        for index in rows.indices {
            let id = rows[index].taskId
            guard let rect = noteBadge(index) else { continue }
            let wanted = wantsOrbit(index)
            if let view = orbits[id] {
                view.centre(on: rect)
                // Read again on its way down: it goes up anew.
                if wanted, view.isLeaving {
                    view.removeFromSuperview()
                    orbits[id] = nil
                } else {
                    if !wanted {
                        view.leave { [weak self, weak view] in
                            guard let self, let view, orbits[id] === view else { return }
                            orbits[id] = nil
                            redrawDecorations()
                            DispatchQueue.main.async { view.removeFromSuperview() }
                        }
                    }
                    continue
                }
            }
            if wanted { orbits[id] = NoteOrbit(around: rect, in: overlay, sign: AgentPresence.icon) }
        }
    }

    private var shimmers: [String: CALayer] = [:]

    /// The grey leaves the way it came: its edge runs on across the words.
    private func unshimmer(_ id: String) {
        guard let layer = shimmers.removeValue(forKey: id) else { return }
        guard let slit = layer.mask as? CAGradientLayer else { return layer.removeFromSuperlayer() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { layer.removeFromSuperlayer() } }
        slit.removeAllAnimations()
        Self.wipe(slit, colors: [.clear, .black, .black], fill: .forwards)
        CATransaction.commit()
    }

    /// A soft edge crossing the words from left to right.
    private static func wipe(_ slit: CAGradientLayer, colors: [NSColor], fill: CAMediaTimingFillMode) {
        let hold = CABasicAnimation(keyPath: "colors")
        hold.fromValue = colors.map(\.cgColor)
        hold.toValue = colors.map(\.cgColor)
        let cross = CABasicAnimation(keyPath: "locations")
        cross.fromValue = [-0.4, 0, 0]
        cross.toValue = [1, 1.4, 1.4]
        cross.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        for (key, animation) in [("tint", hold), ("cross", cross)] {
            animation.duration = Motion.Time.slow
            animation.fillMode = fill
            animation.isRemovedOnCompletion = fill != .forwards
            slit.add(animation, forKey: key)
        }
    }

    /// Words of a task an agent is at turn grey from the left, then a band of
    /// light keeps running along them (owner 2026-12-19): the words in the
    /// paper's colour, seen through a mask.
    private func shimmer(_ index: Int) {
        let id = rows[index].taskId
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let overlay, let ground = overlay.layer,
              let manager = textLayoutManager, let content = manager.textContentManager,
              index + firstRowParagraph < paragraphStarts.count,
              let location = content.location(
                  content.documentRange.location, offsetBy: paragraphStarts[index + firstRowParagraph]),
              let fragment = manager.textLayoutFragment(for: location)
        else { return }
        let origin = textContainerOrigin
        let frame = fragment.layoutFragmentFrame
        let bounds = fragment.renderingSurfaceBounds
        let room = bounds.offsetBy(dx: origin.x + frame.minX, dy: origin.y + frame.minY)
        let key = "\(rows[index].title)|\(room)"
        if shimmers[id]?.name == key { return }
        // Words retyped or moved are grey already: no second entrance.
        let arrives = shimmers[id] == nil
        shimmers[id]?.removeFromSuperlayer()
        let scale = window?.backingScaleFactor ?? 2
        let words = NSImage(size: room.size, flipped: true) { [effectiveAppearance] rect in
            effectiveAppearance.performAsCurrentDrawingAppearance {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                fragment.draw(at: CGPoint(x: -bounds.minX, y: -bounds.minY), in: context)
                context.setBlendMode(.sourceIn)
                context.setFillColor(Palette.contentBG.withAlphaComponent(0.7).cgColor)
                context.fill(rect)
            }
            return true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let layer = CALayer()
        layer.name = key
        layer.frame = room
        layer.contents = words.layerContents(forContentsScale: scale)
        layer.contentsScale = scale
        let slit = CAGradientLayer()
        slit.frame = CGRect(origin: .zero, size: room.size)
        slit.startPoint = CGPoint(x: 0, y: 0.5)
        slit.endPoint = CGPoint(x: 1, y: 0.5)
        slit.colors = [NSColor.black.cgColor, NSColor.clear.cgColor, NSColor.black.cgColor]
        slit.locations = [-0.6, -0.3, 0]
        let run = CABasicAnimation(keyPath: "locations")
        run.fromValue = [-0.6, -0.3, 0]
        run.toValue = [1, 1.3, 1.6]
        run.duration = Motion.Time.sweep
        run.repeatCount = .infinity
        if arrives { run.beginTime = slit.convertTime(CACurrentMediaTime(), from: nil) + Motion.Time.slow }
        slit.add(run, forKey: "run")
        if arrives { Self.wipe(slit, colors: [.black, .clear, .clear], fill: .removed) }
        layer.mask = slit
        ground.addSublayer(layer)
        CATransaction.commit()
        shimmers[id] = layer
    }

    var hidesTree = false {
        didSet { needsDisplay = true }
    }

    /// The column this editor stands in.
    var enclosingColumn: ColumnView? {
        sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? ColumnView }.first
    }

    /// Where the dragged row's checkbox is, for the card's handle.
    func checkboxFrame(of rowId: String) -> NSRect? {
        guard let manager = textLayoutManager, let content = manager.textContentManager,
              let index = rows.firstIndex(where: { $0.id == rowId }),
              index + firstRowParagraph < paragraphStarts.count,
              let location = content.location(
                  content.documentRange.location, offsetBy: paragraphStarts[index + firstRowParagraph]
              ),
              let fragment = manager.textLayoutFragment(for: location)
        else { return nil }
        return checkboxRect(
            index, lineTop: textContainerOrigin.y + fragment.layoutFragmentFrame.minY,
            originX: textContainerOrigin.x
        )
    }

    /// A picture of the dragged rows as they will wrap `shift` levels from
    /// where they are: indented there for the shot and put back at once —
    /// nothing of it reaches the screen.
    func picture(of rowIds: [String], shifted shift: Int) -> (image: NSImage, split: CGFloat)? {
        guard let storage = textStorage else { return nil }
        let indices = rows.indices.filter { rowIds.contains(rows[$0].id) }
        guard let first = rowIds.first else { return nil }
        func indent(by levels: Int) {
            storage.beginEditing()
            for index in indices {
                let paragraph = index + firstRowParagraph
                guard paragraph < paragraphStarts.count, paragraphStarts[paragraph] < storage.length
                else { continue }
                let range = (storage.string as NSString)
                    .paragraphRange(for: NSRange(location: paragraphStarts[paragraph], length: 0))
                guard let old = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                    as? NSParagraphStyle, let style = old.mutableCopy() as? NSMutableParagraphStyle
                else { continue }
                style.headIndent += CGFloat(levels) * Layout.nestingStep
                style.firstLineHeadIndent += CGFloat(levels) * Layout.nestingStep
                storage.addAttribute(.paragraphStyle, value: style, range: range)
                rows[index].depth = .init(Int(rows[index].depth) + levels)
            }
            storage.endEditing()
        }
        // The drag's pictures lie over the text; they stay out of the shot.
        let covers = subviews.compactMap { $0 as? DragStage }.filter { !$0.isHidden }
        covers.forEach { $0.isHidden = true }
        indent(by: shift)
        liftedRow = first
        rendersAll = true
        bareBadges = true
        defer {
            indent(by: -shift)
            liftedRow = nil
            rendersAll = false
            bareBadges = false
            covers.forEach { $0.isHidden = false }
            needsDisplay = true
        }
        let frames = rowBlocks().filter { rowIds.contains($0.rowId) }.map(\.frame)
        guard let frame = frames.dropFirst().reduce(frames.first, { $0?.union($1) }),
              let rep = bitmapImageRepForCachingDisplay(in: frame)
        else { return nil }
        cacheDisplay(in: frame, to: rep)
        let image = NSImage(size: frame.size)
        image.addRepresentation(rep)
        return (image, textEnd(of: first, block: frames[0].height))
    }

    /// How far down a row's block its words end: what hangs under them (its
    /// pictures) starts there.
    func textEnd(of rowId: String, block height: CGFloat) -> CGFloat {
        let images = rows.first { $0.id == rowId }?.images ?? []
        return height - TaskImages.blockHeight(images) - Layout.rowSpacing / 2
    }

    /// Where the first block starts (under the Backlog's placeholder line).
    var blocksTop: CGFloat {
        textContainerOrigin.y - Layout.rowSpacing / 2
            + (showsPlaceholder ? Typography.taskLineHeight + Layout.rowSpacing : 0)
    }

    /// TextKit draws only the text in view; pictures of the whole column
    /// need all of it.
    /// Pictures for a drag leave the front video without its painted disc:
    /// real glass rides on them (owner 2026-12-20: «стекло пропадает»).
    var bareBadges = false

    /// Where the play glass stands over the pictures inside `frame`, in the
    /// editor's coordinates.
    func videoBadges(in frame: NSRect) -> [NSRect] {
        let side = Layout.playButtonSide
        return rows.indices.compactMap { index in
            guard let front = rows[index].images.first, TaskImages.isVideo(front),
                  let rect = pictureFrames(row: index).first(where: { $0.path == front })?.rect,
                  frame.contains(CGPoint(x: rect.midX, y: rect.midY))
            else { return nil }
            return NSRect(
                x: (rect.midX - side / 2).rounded(), y: (rect.midY - side / 2).rounded(),
                width: side, height: side
            )
        }
    }

    var rendersAll = false {
        didSet {
            // Off screen the glass comes out as a blank white disc over the
            // painted sign, which is what a drag's pictures would take.
            // Taken out, not hidden: the capture draws hidden glass too.
            for glass in glasses.values {
                if rendersAll { glass.removeFromSuperview() } else { overlay?.addSubview(glass) }
            }
            textLayoutManager?.textViewportLayoutController.layoutViewport()
            needsDisplay = true
        }
    }

    override func viewportBounds(for controller: NSTextViewportLayoutController) -> CGRect {
        rendersAll ? bounds : super.viewportBounds(for: controller)
    }

    /// Every row on its own, subtasks too, for dragging. `lastDepth` is the
    /// row's own depth. Edges sit on half points, so neighbours leave no
    /// hairline between their pictures.
    func rowBlocks() -> [Block] {
        blocks(grouped: false).map { block in
            var block = block
            let top = (block.frame.minY * 2).rounded() / 2
            let bottom = (block.frame.maxY * 2).rounded() / 2
            block.frame.origin.y = top
            block.frame.size.height = bottom - top
            return block
        }
    }

    func blocks(grouped: Bool = true) -> [Block] {
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return [] }
        manager.ensureLayout(for: manager.documentRange)
        var result: [Block] = []
        for (index, row) in rows.enumerated() {
            let paragraph = index + firstRowParagraph
            guard paragraph < paragraphStarts.count,
                  let location = content.location(
                      content.documentRange.location, offsetBy: paragraphStarts[paragraph]
                  ),
                  let fragment = manager.textLayoutFragment(for: location)
            else { continue }
            let textHeight = fragment.textHeight
            let top = textContainerOrigin.y + fragment.layoutFragmentFrame.minY - Layout.rowSpacing / 2
            let bottom = top + textHeight + TaskImages.blockHeight(row.images) + Layout.rowSpacing
            if !grouped || row.depth == 0 || result.isEmpty {
                result.append(Block(
                    taskId: row.taskId, rowId: row.id,
                    frame: NSRect(x: 0, y: top, width: bounds.width, height: bottom - top)
                ))
            } else {
                result[result.count - 1].frame.size.height = bottom - result[result.count - 1].frame.minY
            }
            result[result.count - 1].lastDepth = Int(row.depth)
        }
        return result
    }

    /// The trailing empty line after the last "\n" — the row a typist
    /// usually leaves under the caret. TextKit 2 gives the last empty
    /// paragraph no layout fragment of its own, so blocks() misses it; the
    /// slide pictures it apart, or it vanishes under the stage and blinks
    /// back at the end (owner 2026-12-16). In editor coordinates.
    func trailingEmptyLine() -> NSRect? {
        guard let manager = textLayoutManager else { return nil }
        manager.ensureLayout(for: manager.documentRange)
        guard let top = emptyLastLineTop() else { return nil }
        return NSRect(
            x: 0, y: textContainerOrigin.y + top,
            width: bounds.width, height: Typography.taskLineHeight + Layout.rowSpacing
        )
    }

    /// Waits to see whether the press at `event` becomes a drag; consumes
    /// the events up to then.
    private func startsDrag(_ event: NSEvent) -> Bool {
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return false }
            if hypot(
                next.locationInWindow.x - event.locationInWindow.x,
                next.locationInWindow.y - event.locationInWindow.y
            ) > 4 { return true }
        }
        return false
    }

    /// The row whose pictures are at `point`.
    private func pictureRow(at point: NSPoint) -> Int? {
        guard let paragraph = paragraphIndex(at: point), paragraph >= firstRowParagraph,
              paragraph - firstRowParagraph < rows.count,
              !rows[paragraph - firstRowParagraph].images.isEmpty,
              let manager = textLayoutManager,
              let fragment = manager.textLayoutFragment(for: NSPoint(
                  x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y
              ))
        else { return nil }
        let index = paragraph - firstRowParagraph
        let textHeight = fragment.textHeight
        let top = textContainerOrigin.y + fragment.layoutFragmentFrame.minY + textHeight
        let left = textContainerOrigin.x + textLead + CGFloat(rows[index].depth) * Layout.nestingStep
        let area = NSRect(x: left, y: top, width: 160, height: TaskImages.blockHeight(rows[index].images))
        return area.contains(point) ? index : nil
    }

    /// The shown pictures of the row at `index`, front first, in view
    /// coordinates.
    private func pictureFrames(row index: Int) -> [(path: String, rect: CGRect)] {
        let paragraph = index + firstRowParagraph
        guard rows.indices.contains(index), !rows[index].images.isEmpty, paragraph < paragraphStarts.count,
              let manager = textLayoutManager, let content = manager.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: paragraphStarts[paragraph]),
              let fragment = manager.textLayoutFragment(for: location)
        else { return [] }
        return TaskImages.frames(rows[index].images, at: CGPoint(
            x: textContainerOrigin.x + textLead + CGFloat(visualDepth(index)) * Layout.nestingStep,
            y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY + fragment.textHeight + Layout.imageGap
        ))
    }

    /// The video whose play disc is a glass view rather than paint: the front
    /// picture of a row that stands still.
    private func glassPath(row index: Int) -> String? {
        guard let front = rows[index].images.first, TaskImages.isVideo(front) else { return nil }
        if bareBadges { return front }
        guard !rendersAll, rows[index].id != liftedRow, shuffle(of: rows[index].taskId) == nil
        else { return nil }
        return front
    }

    /// The glass discs, by task. They live in the overlay, above its pictures.
    private var glasses: [String: NSGlassEffectView] = [:]
    private var glassDue = false

    /// After the draw: views are not moved from inside it.
    func setNeedsGlass() {
        guard !glassDue, !rendersAll else { return }
        glassDue = true
        DispatchQueue.main.async { [weak self] in
            self?.glassDue = false
            self?.placeGlass()
        }
    }

    func placeGlass() {
        // Not while a drag takes its pictures: the glass stays hidden, or it
        // is shot where it stood, a blank disc beside the moved video.
        guard let overlay, !rendersAll else { return }
        var left = glasses
        for index in rows.indices {
            guard let path = glassPath(row: index),
                  let rect = pictureFrames(row: index).first(where: { $0.path == path })?.rect
            else { continue }
            let id = rows[index].taskId
            let glass = left.removeValue(forKey: id) ?? {
                let glass = TaskImages.playGlass()
                overlay.addSubview(glass)
                glasses[id] = glass
                return glass
            }()
            let side = Layout.playButtonSide
            let origin = CGPoint(x: (rect.midX - side / 2).rounded(), y: (rect.midY - side / 2).rounded())
            if glass.frame.origin != origin { glass.setFrameOrigin(origin) }
            // It grows with its card: the layer is scaled about its middle, so
            // nothing is laid out or drawn again and the sign cannot hop.
            let grown = 1 + 0.05 * (pictureLift[path] ?? 0)
            let shift = side * (1 - grown) / 2
            glass.wantsLayer = true
            glass.layer?.transform = CATransform3DConcat(
                CATransform3DMakeScale(grown, grown, 1), CATransform3DMakeTranslation(shift, shift, 0)
            )
        }
        for (id, glass) in left {
            glass.removeFromSuperview()
            glasses[id] = nil
        }
    }

    func pictureSet(at point: NSPoint) -> (paths: [String], index: Int)? {
        guard let row = pictureRow(at: point),
              let hit = pictureFrames(row: row).first(where: { $0.rect.contains(point) }),
              let index = rows[row].images.firstIndex(of: hit.path)
        else { return nil }
        return (rows[row].images, index)
    }

    func pictureRect(for path: String) -> NSRect? {
        guard let row = rows.firstIndex(where: { $0.images.contains(path) }) else { return nil }
        let frames = pictureFrames(row: row)
        // A fourth picture and on lie under the stack: zoom into its front.
        return (frames.first { $0.path == path } ?? frames.first)?.rect
    }

    /// Tap on a task row — opens the inspector.
    var onTaskTap: ((String) -> Void)?

    // Leading edges inside the text container. The container inset supplies
    // the list/row padding; these are relative to the container origin:
    // checkbox x = 8 + 24·depth, task text x = 32 + 24·depth.
    // The pane's rows start at the title's edge; subtasks stand one step in,
    // under the tree that hangs from the «Подзадачи» header.
    // The row's box grew about its own centre (owner 2026-12-23): the centre
    // keeps the column sign's axis and the words stand where they stood.
    private var checkboxLead: CGFloat {
        (isPage ? textStep - Layout.nestingStep : 8) - (Layout.rowCheckboxSize - Layout.checkboxSize) / 2
    }
    private var textLead: CGFloat {
        checkboxLead + Layout.rowCheckboxSize + Layout.rowCheckboxGap
    }

    /// The column's one UI rule besides title and icon (see `ColumnPresentation`).
    private var showsPlaceholder: Bool {
        !isPage && column.presentation.showsPlaceholder
    }

    /// Paragraph index of the first task row: 1 in the Backlog, where the
    /// virtual placeholder is the empty paragraph 0; 0 elsewhere.
    private var firstRowParagraph: Int { showsPlaceholder ? 1 : 0 }

    init(column: ColumnId, store: BoardStore, pageTaskId: String? = nil) {
        self.column = column
        self.store = store
        self.pageTaskId = pageTaskId
        self.translator = EditTranslator(column: column)

        // TextKit 2 stack. `NSTextView(frame:textContainer:)` adopts the
        // container's `NSTextLayoutManager`, so the view stays TextKit 2.
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        contentStorage.addTextLayoutManager(layoutManager)
        layoutManager.textContainer = container

        super.init(frame: .zero, textContainer: container)

        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Configuration

    private func configure() {
        if isPage {
            // The host sets the height from the text; AppKit's own growing
            // never gives it back.
            isVerticallyResizable = false
            minSize = .zero
        }
        delegate = self
        textLayoutManager?.delegate = self
        isEditable = true
        isSelectable = true
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        usesFindBar = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        drawsBackground = false
        insertionPointColor = Palette.textPrimary
        font = .systemFont(ofSize: Typography.taskSize)
        textColor = Palette.textPrimary
        // listPadY 8 + rowPadY 8 (Sketch: Scroll View 0,52 → Stack 2 12,0 →
        // Basic 6C325A2F y=8 → Stack 3 y=8 → текст): первая строка на 16 pt
        // ниже шапки. По горизонтали listPadX 12 + listInnerPadX 4.
        textContainerInset = isPage
            // Air between the bar's boxes and the title.
            ? NSSize(width: 0, height: Self.pageTop / 2)
            : NSSize(width: Layout.listPadX + Layout.listInnerPadX,
                     height: Layout.listPadY + Layout.rowPadY)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        typingAttributes = attributes(forDepth: 0)

        let overlay = DecorationOverlay(frame: bounds)
        overlay.owner = self
        // The tear lines run past the editor to the page's edges.
        overlay.clipsToBounds = false
        overlay.autoresizingMask = [.width, .height]
        // Drawn anew at every size: stretched old pixels slid the note marks
        // away from their words while the window was pulled.
        overlay.layerContentsRedrawPolicy = .duringViewResize
        overlay.layerContentsPlacement = .topLeft
        self.overlay = overlay
        NotificationCenter.default.addObserver(
            self, selector: #selector(agentMoved), name: AgentPresence.changed, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(openTaskMoved), name: Self.openTaskChanged, object: nil
        )
        addSubview(overlay)
        if isPage {
            addSubview(addButton)
            // Hover plates stand a little past the text's edge.
            clipsToBounds = false
        }
    }

    // MARK: - TextKit 2 fragment factory

    /// All task paragraphs use the task font, so one centered fragment class
    /// serves the whole column.
    nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = CenteredTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        fragment.marked = self
        return fragment
    }

    // MARK: - Rows

    /// The rows this editor shows, fresh from the store. In page mode: the
    /// task and its descendants, depths counted from the task, its pictures
    /// left out (the pane shows them below); empty when the task is gone.
    func fetchRows() -> [TaskRow] {
        guard let pageTaskId else { return store.snapshot(column) }
        for candidate in ColumnId.all {
            let all = store.snapshot(candidate)
            guard let start = all.firstIndex(where: { $0.taskId == pageTaskId }) else { continue }
            let depth = all[start].depth
            var page = [all[start]]
            for row in all[(start + 1)...] {
                if row.depth <= depth { break }
                page.append(row)
            }
            column = candidate
            translator = EditTranslator(scope: .task(rootId: page[0].id, column: candidate))
            subtaskCount = Self.count(page)
            if folded { page.removeLast(page.count - 1) }
            page[0].images = []
            page[0].parent = nil
            for index in page.indices { page[index].depth -= depth }
            return page
        }
        return []
    }

    /// The page shows its title alone; the subtasks are in the pane's pill.
    var folded = false {
        didSet {
            guard folded != oldValue else { return }
            addButton.isHidden = folded
        }
    }

    /// Folds or unfolds on the spot; the pane makes the way between.
    func fold(_ on: Bool) {
        guard on != folded else { return }
        flushPendingRename()
        folded = on
        apply(rows: fetchRows())
        // The title's own room changed with it.
        roomForProps()
        refreshHeight()
        placeAddButton()
        layoutSubtreeIfNeeded()
    }

    /// The direct subtasks, shown or folded.
    private(set) var subtaskCount = (done: 0, all: 0)

    private static func count(_ page: [TaskRow]) -> (done: Int, all: Int) {
        let direct = page.dropFirst().filter { $0.depth == page[0].depth + 1 }
        return (direct.filter(\.done).count, direct.count)
    }

    /// A new subtask is on its way into a folded page: it must open first.
    var onUnfold: (() -> Void)?

    /// Where the «Подзадачи» line lies, in the editor's own space.
    var subtasksLine: NSRect {
        NSRect(
            x: Self.pageEdge, y: noteTop() + noteHeight + Self.subtasksLabelTop,
            width: bounds.width - 2 * Self.pageEdge, height: Typography.taskLineHeight
        )
    }

    /// The end of the page with its subtasks folded away.
    var foldedHeight: CGFloat { subtasksLine.minY - Self.subtasksLabelTop + textContainerInset.height }

    /// The pill on its way lays the list out behind it, or takes it along:
    /// only what is below `front` shows, and the rest comes up to `rest`.
    func reveal(below front: CGFloat, rest: CGFloat) {
        let top = subtasksLine.minY - Self.subtasksLabelTop
        let mask = layer?.mask ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if mask.sublayers == nil {
            let head = CALayer(), list = CAGradientLayer()
            head.backgroundColor = .black
            mask.addSublayer(head)
            mask.addSublayer(list)
        }
        // Wider than the page: plates and buttons stand past its edges.
        let wide = bounds.insetBy(dx: -100, dy: 0)
        mask.frame = bounds
        mask.sublayers?[0].frame = NSRect(x: wide.minX, y: -100, width: wide.width, height: top + 100)
        let room = max(bounds.height - top, 1), soft: CGFloat = 32
        if let list = mask.sublayers?[1] as? CAGradientLayer {
            list.frame = NSRect(x: wide.minX, y: top, width: wide.width, height: room)
            list.colors = [CGColor(gray: 0, alpha: min(max(rest, 0), 1)), CGColor.black]
            let edge = (front - top) / room
            list.locations = [NSNumber(value: Double(edge)), NSNumber(value: Double(edge + soft / room))]
        }
        layer?.mask = mask
        CATransaction.commit()
    }

    func endReveal() { layer?.mask = nil }

    /// The title's height, all its lines.
    var titleHeight: CGFloat { max(titleFragment?.textHeight ?? 0, Typography.detailTitleLineHeight) }

    /// The indent level drawn.
    private func visualDepth(_ index: Int) -> Int {
        Int(rows[index].depth)
    }

    private func isTitleRow(_ index: Int) -> Bool { isPage && index == 0 }

    private func lineHeight(_ index: Int) -> CGFloat {
        isTitleRow(index) ? Typography.detailTitleLineHeight : Typography.taskLineHeight
    }

    private func font(_ index: Int) -> NSFont {
        isTitleRow(index)
            ? .systemFont(ofSize: Typography.detailTitleSize, weight: .medium)
            : .systemFont(ofSize: Typography.taskSize)
    }

    /// Room under a row: the common gap, its pictures, and under a page's
    /// title the properties, the note and the «Подзадачи» header.
    private func spacingAfter(_ index: Int, in list: [TaskRow]) -> CGFloat {
        // Subtasks in the pane read as a list in prose (owner 2026-12-12);
        // the column keeps its own gap.
        (isPage && index > 0 ? 8 : Layout.rowSpacing)
            + TaskImages.blockHeight(list[index].images)
            + (isTitleRow(index) ? titleExtra : 0)
    }

    /// Everything that stands between a page's title and its first subtask.
    private var titleExtra: CGFloat {
        (props != nil ? propsHeight : 0) + Self.noteGap + noteHeight
            + (folded ? 0 : Self.subtasksHeaderHeight)
    }

    private static let noteGap: CGFloat = 16

    /// The room the note takes; its view is laid over it by the pane.
    var noteHeight: CGFloat = 0 {
        didSet {
            guard abs(oldValue - noteHeight) > 0.5 else { return }
            roomForProps()
            placeAddButton()
            refreshHeight()
        }
    }

    private var titleFragment: NSTextLayoutFragment? {
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return nil }
        return manager.textLayoutFragment(for: content.documentRange.location)
    }

    /// Where the note's room starts, for a title laid out from `top`.
    private func noteTop(titleTop top: CGFloat, textHeight: CGFloat) -> CGFloat {
        top + max(textHeight, Typography.detailTitleLineHeight)
            + (props != nil ? propsHeight : 0) + Self.noteGap
    }

    /// Where the note stands, in the editor's own space.
    func noteTop() -> CGFloat {
        let fragment = titleFragment
        return noteTop(
            titleTop: textContainerOrigin.y + (fragment?.layoutFragmentFrame.minY ?? 0),
            textHeight: fragment?.textHeight ?? 0
        )
    }

    /// The «+» at the end of the «Подзадачи» line.
    private lazy var addButton: BareButton = {
        let button = BareButton(symbol: "plus", hoverPadding: 0)
        button.setAccessibilityLabel(L10n.Column.addSubtask)
        button.toolTip = L10n.Column.addSubtask
        button.press = { [weak self] in self?.addSubtask() }
        return button
    }()

    private static let addInset: CGFloat = 5.5

    private func placeAddButton() {
        guard isPage, !rows.isEmpty else { return }
        let side = Typography.taskLineHeight
        addButton.frame = NSRect(
            // Its plus, not its box, keeps the page's right margin.
            x: bounds.width - Self.pageEdge - side + Self.addInset,
            y: noteTop() + noteHeight + Self.subtasksLabelTop,
            width: side, height: side
        )
    }

    /// A new subtask at the end of the list, with the caret in it.
    func addSubtask() {
        flushPendingRename()
        if folded { onUnfold?() }
        guard let root = fetchRows().first else { return }
        let last = fetchRows().last { $0.depth == 1 }?.id
        do {
            try store.dispatch([.create(column: column, after: last, parent: root.id, title: "")])
        } catch {
            NSSound.beep()
            store.reloadAll()
            return
        }
        apply(rows: fetchRows())
        window?.makeFirstResponder(self)
        setCaret((string as NSString).length)
    }

    /// The room the properties take; changing it lays the title out again.
    var propsHeight: CGFloat = 0 {
        didSet {
            guard oldValue != propsHeight, props != nil else { return }
            roomForProps()
            if !rows.isEmpty { refreshHeight() }
        }
    }

    /// The task's properties, in a room of their own between the page's
    /// title and «Подзадачи».
    var props: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let props { addSubview(props) }
            needsLayout = true
            guard (oldValue == nil) != (props == nil) else { return }
            roomForProps()
        }
    }

    private func roomForProps() {
        needsLayout = true
        guard !hasMarkedText(), !rows.isEmpty, let textStorage, let range = titleRange(0) else { return }
        textStorage.setAttributes(
            rowAttributes(0, in: rows), range: (string as NSString).paragraphRange(for: range)
        )
        needsDisplay = true
    }

    private func placeProps() {
        guard let props, let manager = textLayoutManager, let content = manager.textContentManager,
              let fragment = manager.textLayoutFragment(for: content.documentRange.location)
        else { return }
        props.frame = NSRect(
            x: textContainerOrigin.x - TaskProps.bleed,
            y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY + fragment.textHeight + TaskProps.lead,
            width: bounds.width - 2 * textContainerOrigin.x + TaskProps.bleed,
            height: max(propsHeight - TaskProps.lead - TaskProps.tail, 0)
        )
    }

    private static let subtasksHeaderHeight: CGFloat = 50.5
    /// Inside the header's room: the dashed rule, then the label's line.
    private static let subtasksRuleTop: CGFloat = 16
    private static let subtasksLabelTop: CGFloat = 33.5

    /// Attributes of the row's paragraph.
    private func rowAttributes(_ index: Int, in list: [TaskRow]) -> [NSAttributedString.Key: Any] {
        let depth = Int(list[index].depth)
        var attributes = attributes(
            forDepth: depth,
            spacingAfter: spacingAfter(index, in: list)
        )
        // Room for the note badge after the words.
        if !isTitleRow(index), list[index].hasNote,
           let style = attributes[.paragraphStyle] as? NSMutableParagraphStyle
        {
            style.tailIndent = -(Self.badgeSize.width + 6)
        }
        if isTitleRow(index), let style = attributes[.paragraphStyle] as? NSMutableParagraphStyle {
            style.firstLineHeadIndent = titleLead
            style.headIndent = titleLead
            style.minimumLineHeight = lineHeight(index)
            style.maximumLineHeight = lineHeight(index)
            attributes[.font] = font(index)
        }
        attributes[.yattTaskId] = list[index].taskId
        attributes[.yattDepth] = depth
        return attributes
    }

    // MARK: - Snapshot -> text

    /// Stacks being re-dealt after their order changed: the order they had,
    /// and when they started.
    private var shuffles: [String: (from: [String], start: CFTimeInterval)] = [:]
    private static let shuffleDuration: CFTimeInterval = 0.12

    private func noteShuffles(to newRows: [TaskRow]) {
        let old = Dictionary(rows.map { ($0.taskId, $0.images) }, uniquingKeysWith: { a, _ in a })
        for row in newRows where row.images.count > 1 {
            guard let before = old[row.taskId], before.count > 1, before != row.images else { continue }
            shuffles[row.taskId] = (before, CACurrentMediaTime())
        }
    }

    /// The running shuffle of a task's stack, forgotten once it has landed.
    private func shuffle(of taskId: String) -> (from: [String], progress: CGFloat)? {
        guard let running = shuffles[taskId] else { return nil }
        let progress = (CACurrentMediaTime() - running.start) / Self.shuffleDuration
        if progress >= 1 {
            shuffles[taskId] = nil
            return nil
        }
        return (running.from, CGFloat(progress))
    }

    /// Replace the editor content with the column's authoritative snapshot.
    /// The focused paragraph keeps its live text while a `Rename` is pending,
    /// so an echo from another command cannot erase typing in progress.
    func apply(rows newRows: [TaskRow], caret: Int? = nil, forceFullRebuild: Bool = false) {
        noteShuffles(to: newRows)
        guard !isApplyingSnapshot else { return }
        land(newRows)

        var effective = newRows
        if let pending = pendingRename,
           let index = newRows.firstIndex(where: { $0.taskId == pending.taskId }),
           let live = paragraphTitle(at: index + firstRowParagraph),
           live != pending.title
        {
            effective[index].title = live
        }

        let focus = currentFocus()
        let caretWasSeen = caretRow.flatMap(rowArea).map { $0.intersects(openRect) } ?? true
        let text = render(effective)
        let attributed = attributedText(effective)
        // Attributes carry the checkbox state, so compare the whole attributed
        // string: a `Toggle` keeps the text but must repaint the box.
        let unchanged = !forceFullRebuild && (textStorage?.isEqual(to: attributed) ?? false)

        isApplyingSnapshot = true
        if !unchanged {
            // Step A: edit only the changed paragraphs so TextKit 2 keeps
            // the layout of untouched rows; rebuild when the diff is too
            // coarse or impossible.
            applyDiffed(effective, fullText: attributed, forceFullRebuild: forceFullRebuild)
        }
        // Images change neither the text nor the paragraph attributes when
        // their count keeps the same reserved height (1 → 2), so TextKit would
        // not repaint: do it here.
        rows = effective
        // Rows drive the decorations: repaint them with the text, not on a
        // later pass (checkboxes appeared late after Return).
        overlay?.needsDisplay = true
        paragraphStarts = computeParagraphStarts(text)
        refreshHeight()
        // The echo of our own `Rename` has landed: nothing left to send.
        if let pending = pendingRename,
           let row = effective.first(where: { $0.taskId == pending.taskId }),
           row.title == pending.title
        {
            pendingRename = nil
            renameTimer?.invalidate()
            renameTimer = nil
        }
        isApplyingSnapshot = false

        if let caret {
            setCaret(caret)
        } else if let focus,
                  let index = rows.firstIndex(where: { $0.taskId == focus.taskId }),
                  index + firstRowParagraph < paragraphStarts.count
        {
            let titleLength = (rows[index].title as NSString).length
            // A caret scrolled out of view stays there: a tick further down
            // must not pull the column back to it.
            setCaret(
                paragraphStarts[index + firstRowParagraph]
                    + min(focus.offset, titleLength),
                reveal: caretWasSeen
            )
        } else {
            clampSelection()
        }
        // The caret may not move at all, so no selection change would refresh
        // its indent.
        syncTypingAttributes()

        needsDisplay = true
        // Rows moved under the caret: put its indicator where the text now
        // lies, once it has been laid out (owner 2026-12-13: a caret was left
        // standing between two rows).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Ids of tasks that are gone must not stay picked.
            if !isPage, !BlockPick.ids.isEmpty {
                let live = Set((peers?() ?? [self]).flatMap { $0.rows.map(\.taskId) })
                if !BlockPick.ids.isSubset(of: live) {
                    BlockPick.ids.formIntersection(live)
                    redrawPick()
                }
            }
            guard window?.firstResponder === self else { return }
            updateInsertionPointStateAndRestartTimer(true)
        }
    }

    /// Apply a snapshot with point edits (`ColumnTextDiff`): each edit
    /// replaces its old range with the corresponding slice of the fully
    /// attributed new text, so paragraph attributes come out exactly as a
    /// full rebuild would produce them. All edits run inside one
    /// `beginEditing`/`endEditing` group, highest range first — the ranges
    /// are disjoint, so earlier (lower) offsets stay valid.
    private func applyDiffed(
        _ newRows: [TaskRow], fullText attributed: NSAttributedString,
        forceFullRebuild: Bool = false
    ) {
        guard let storage = textStorage else { return }
        let placeholderVisible = showsPlaceholder
        // Stress probes: `YATT_FULL_REBUILD` runs the whole harness on the
        // pre-step-A replacement path; the `forceFullRebuild` argument forces
        // one same-state application for the pixel comparison.
        #if DEBUG
            if forceFullRebuild
                || ProcessInfo.processInfo.environment["YATT_FULL_REBUILD"] != nil
            {
                storage.setAttributedString(attributed)
                return
            }
        #endif
        guard let edits = ColumnTextDiff.edits(
            old: rows,
            new: newRows,
            placeholderVisible: placeholderVisible
        ) else {
            storage.setAttributedString(attributed)
            return
        }

        // Defence in depth: the diff must be consistent with what is in the
        // storage right now; otherwise rebuild.
        if storage.string != render(rows) {
            storage.setAttributedString(attributed)
            return
        }

        storage.beginEditing()
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            let replacement: NSAttributedString
            if edit.newRange.length == 0 {
                replacement = NSAttributedString()
            } else {
                replacement = attributed.attributedSubstring(from: edit.newRange)
            }
            storage.replaceCharacters(in: edit.range, with: replacement)
        }
        storage.endEditing()
    }

    func flushPendingRename() {
        guard !isApplyingSnapshot, !hasMarkedText() else { return }
        renameTimer?.invalidate()
        renameTimer = nil
        guard let pending = pendingRename else { return }
        pendingRename = nil

        // Owner rule (2026-12-12): the pending rename is stored by TaskId;
        // the SectionId for the command is resolved on the fresh snapshot.
        guard let row = fetchRows().first(where: { $0.taskId == pending.taskId })
        else { return }
        if row.title == pending.title { return }
        do {
            try store.dispatch([.rename(id: row.id, title: pending.title)])
        } catch {
            store.reloadAll()
        }
    }

    /// Commit the pending `Rename` from the next run-loop turn. Used when a
    /// local edit starts in another task: the current edit must reach AppKit
    /// first, so the text storage is not replaced mid-change.
    private func flushPendingRenameSoon() {
        guard !isApplyingSnapshot, !hasMarkedText() else { return }
        renameTimer?.invalidate()
        renameTimer = nil
        guard let pending = pendingRename else { return }
        pendingRename = nil

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Resolve the TaskId on the fresh snapshot inside the dispatch
            // (owner rule 2026-12-12).
            guard let row = self.fetchRows()
                .first(where: { $0.taskId == pending.taskId })
            else { return }
            if row.title == pending.title { return }
            do {
                try self.store.dispatch([.rename(id: row.id, title: pending.title)])
            } catch {
                self.store.reloadAll()
            }
        }
    }

    private func render(_ rows: [TaskRow]) -> String {
        let joined = rows.map(\.title).joined(separator: "\n")
        guard showsPlaceholder else { return joined }
        // The virtual «Type new task…» line is always the first paragraph.
        return rows.isEmpty ? "" : "\n" + joined
    }

    private func attributedText(_ rows: [TaskRow]) -> NSAttributedString {
        let text = render(rows)
        let result = NSMutableAttributedString(string: text, attributes: attributes(forDepth: 0))
        let length = (text as NSString).length
        // Rows start after the placeholder's leading newline in the Backlog.
        var start = firstRowParagraph
        if showsPlaceholder, length > 0 {
            result.addAttributes(
                attributes(forDepth: 0, spacingAfter: Layout.rowSpacing),
                range: NSRange(location: 0, length: 1)
            )
        }

        for (index, row) in rows.enumerated() {
            let titleLength = (row.title as NSString).length
            // Один зазор между всеми соседними строками (владелец
            // 2026-12-12: «между всеми 8»): карточка→карточка,
            // родитель→первая подзадача и подзадача→подзадача одинаковы.
            // A task with images keeps room for them under its text.
            let attributes = rowAttributes(index, in: rows)

            if titleLength > 0 {
                result.addAttributes(
                    attributes,
                    range: NSRange(location: start, length: titleLength)
                )
            } else if start < length {
                // Empty task: the paragraph's only character is its newline.
                result.addAttributes(
                    attributes,
                    range: NSRange(location: start, length: 1)
                )
            }
            start += titleLength + 1
        }
        return result
    }

    private func attributes(
        forDepth depth: Int,
        spacingAfter: CGFloat = Layout.rowSpacing
    ) -> [NSAttributedString.Key: Any] {
        let indent = CGFloat(depth) * Layout.nestingStep
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Typography.taskLineHeight
        paragraph.maximumLineHeight = Typography.taskLineHeight
        paragraph.lineSpacing = 0
        paragraph.paragraphSpacing = spacingAfter
        paragraph.paragraphSpacingBefore = 0
        paragraph.headIndent = textLead + indent
        paragraph.firstLineHeadIndent = textLead + indent
        paragraph.tailIndent = -Layout.rowPadX
        paragraph.lineBreakMode = .byWordWrapping

        return [
            .font: NSFont.systemFont(ofSize: Typography.taskSize),
            .foregroundColor: Palette.textPrimary,
            .paragraphStyle: paragraph,
        ]
    }

    // MARK: - Layout

    func updateSize(width: CGFloat, viewportHeight: CGFloat) {
        let width = max(width, 1)
        if abs(frame.width - width) > 0.5 {
            frame.size.width = width
            // Wrapping depends on the width: cached row strides are invalid.
            strideCache.removeAll()
        }
        textContainer?.containerSize = NSSize(
            width: max(0, width - textContainerInset.width * 2),
            height: CGFloat.greatestFiniteMagnitude
        )
        refreshHeight(viewportHeight: viewportHeight)
    }

    // The scroll view resizes the editor by itself, before anyone asks: the
    // old line breaks are only here to be seen.
    override func setFrameSize(_ newSize: NSSize) {
        var newSize = newSize
        // A tick at the bottom must not pull the column down the screen: what
        // is in view stays, and the room left empty goes as it is scrolled
        // away. Held here: AppKit shrinks the view by itself as rows leave.
        if !isPage, let scroll = enclosingScrollView, scroll.scrolledDown > 0.5 {
            let seen = scroll.contentView.bounds.maxY - scroll.contentInsets.bottom
            newSize.height = max(newSize.height, min(seen, frame.height))
        }
        guard frame.width > 1, abs(frame.width - newSize.width) > 0.5 else {
            return super.setFrameSize(newSize)
        }
        let anchor = topRow()
        super.setFrameSize(newSize)
        strideCache.removeAll()
        // The words take their new breaks in the same frame as the marks
        // and pictures around them.
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        if let anchor {
            refreshHeight()
            hold(anchor)
        }
    }

    /// AppKit ends a live resize by scrolling the first words in view to the
    /// very top: under the header, that is. The column stays where it was.
    override func viewDidEndLiveResize() {
        guard !isPage, let scroll = enclosingScrollView else { return super.viewDidEndLiveResize() }
        let clip = scroll.contentView
        let spot = clip.bounds.origin
        super.viewDidEndLiveResize()
        let back = clip.constrainBoundsRect(NSRect(origin: spot, size: clip.bounds.size)).origin
        guard back != clip.bounds.origin else { return }
        clip.scroll(to: back)
        scroll.reflectScrolledClipView(clip)
    }

    /// The first row in view and how far under the top it stands; nil at the
    /// very top, which stays put by itself.
    private func topRow() -> (rowId: String, offset: CGFloat)? {
        guard !isPage, window != nil, !rows.isEmpty, rows.count <= 300,
              let top = enclosingScrollView?.scrolledDown, top > 0.5,
              let block = rowBlocks().first(where: { $0.frame.maxY > top })
        else { return nil }
        return (block.rowId, block.frame.minY - top)
    }

    /// Where a column is scrolled: its top row, or in a long column, whose
    /// rows are not all laid out, only how far down.
    struct Place {
        let down: CGFloat
        fileprivate let row: (rowId: String, offset: CGFloat)?
    }

    /// Nil at the very top.
    var place: Place? {
        guard let down = enclosingScrollView?.scrolledDown, down > 0.5 else { return nil }
        return Place(down: down, row: topRow())
    }

    func go(to place: Place) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let spot = NSPoint(x: clip.bounds.minX, y: place.down - scroll.contentInsets.top)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: spot, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
        if let row = place.row { hold(row) }
    }

    /// What was at the top stays at the top, however the rows above wrap.
    private func hold(_ anchor: (rowId: String, offset: CGFloat)) {
        guard let scroll = enclosingScrollView,
              let block = rowBlocks().first(where: { $0.rowId == anchor.rowId })
        else { return }
        let clip = scroll.contentView
        let spot = NSPoint(x: clip.bounds.minX, y: block.frame.minY - anchor.offset - scroll.contentInsets.top)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: spot, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func refreshHeight(viewportHeight: CGFloat? = nil) {
        if isPage, let layoutManager = textLayoutManager {
            // A page is short and sits inside the pane's scroll view: lay it
            // out in full and take exactly its height.
            layoutManager.ensureLayout(for: layoutManager.documentRange)
            // Not `usageBoundsForTextContainer`: it only grows, so deleted
            // lines left a hole. Measure where the last line ends.
            var last: NSTextLayoutFragment?
            layoutManager.enumerateTextLayoutFragments(
                from: layoutManager.documentRange.endLocation, options: [.reverse, .ensuresLayout]
            ) { fragment in
                last = fragment
                return false
            }
            var bottom = last?.layoutFragmentFrame.maxY ?? Typography.detailTitleLineHeight
            // With no subtasks the room under the title ends the page: a
            // last row's spacing is not part of its frame.
            if rows.count <= 1 { bottom += titleExtra }
            // The room kept after the last row for its pictures is not part
            // of its frame: without it the note below ran under them.
            if rows.count > 1, let row = rows.last {
                bottom += TaskImages.blockHeight(row.images)
            }
            // An empty last line has no fragment of its own; the previous
            // one already includes it as an extra line when the text ends in
            // a newline.
            if let last, string.hasSuffix("\n"),
               last.textLineFragments.last?.characterRange.length != 0
            {
                bottom += Layout.rowSpacing + Typography.taskLineHeight
            }
            let height = max(
                Typography.detailTitleLineHeight, ceil(bottom)
            ) + textContainerInset.height * 2
            if abs(frame.height - height) > 0.5 {
                frame.size.height = height
            }
            return
        }
        // TextKit 2 lays out only what the viewport needs (the scroll view
        // drives it); no full-document layout pass here — forcing one cost
        // ~100 ms at 500 rows (stress spike 2d). The document height comes
        // from the measured row strides plus an estimate for the rows
        // TextKit has not laid out yet; scrolling refines it.
        let viewport = max(
            viewportHeight ?? enclosingScrollView.map {
                $0.contentView.bounds.height - $0.contentInsets.top - $0.contentInsets.bottom
            } ?? 0, 1
        )
        var measured = documentHeightEstimate()
        // A board of ordinary size is laid out whole: guessed heights stopped
        // the scroll short of the last rows until they had been drawn.
        if rows.count <= 300, let manager = textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
            manager.enumerateTextLayoutFragments(
                from: manager.documentRange.endLocation, options: [.reverse, .ensuresLayout]
            ) { fragment in
                measured = fragment.layoutFragmentFrame.maxY
                    + TaskImages.blockHeight(rows.last?.images ?? [])
                    + Layout.rowSpacing
                return false
            }
        }
        let proposed = max(viewport, ceil(measured + textContainerInset.height * 2))
        // A column that fits must not stir at all.
        enclosingScrollView?.verticalScrollElasticity = proposed > viewport + 0.5 ? .automatic : .none
        if abs(frame.height - proposed) > 0.5 {
            frame.size.height = proposed
        }
    }

    /// Real row strides (row top → next row top) recorded from the fragments
    /// TextKit laid out for the viewport; keyed by task id + depth (indent
    /// changes wrapping; the TaskId survives moves and their undo — the cache
    /// follows the task, not its section). Cleared on width change.
    private var strideCache: [String: CGFloat] = [:]

    private func strideKey(for row: TaskRow) -> String {
        "\(row.taskId):\(row.depth):\(row.images.isEmpty)"
    }

    /// Total document height without forcing layout: the sum of the measured
    /// strides, plus the average measured stride for the rows not laid out
    /// yet (a fresh column uses the minimum row stride). As scrolling lays
    /// out more fragments, `recordStrides` refines the estimate, so the
    /// scrollbar thumb approaches its exact size.
    private func documentHeightEstimate() -> CGFloat {
        var total: CGFloat = 0
        var measuredTotal: CGFloat = 0
        var measuredCount = 0
        for row in rows {
            if let stride = strideCache[strideKey(for: row)] {
                measuredTotal += stride
                measuredCount += 1
                total += stride
            }
        }
        let average = measuredCount > 0
            ? measuredTotal / CGFloat(measuredCount)
            : Layout.rowSpacing + Typography.taskLineHeight
        total += average * CGFloat(rows.count - measuredCount)
        return total
    }

    /// Record the real strides of whatever fragments TextKit has laid out.
    /// Called from `draw`: only on-screen fragments are enumerated and
    /// nothing is laid out on their behalf.
    private func recordStrides() {
        guard let layoutManager = textLayoutManager, !rows.isEmpty else { return }
        var previousMinY: CGFloat?
        var previousRow: TaskRow?
        var lastFragment: NSTextLayoutFragment?
        _ = layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.location, options: []
        ) { fragment in
            defer { lastFragment = fragment }
            let minY = fragment.layoutFragmentFrame.minY
            guard let paragraph = self.paragraphIndex(for: fragment.rangeInElement.location),
                  paragraph >= self.firstRowParagraph
            else { return true }
            let row = self.rows[paragraph - self.firstRowParagraph]
            if let previousMinY, let previousRow {
                self.strideCache[self.strideKey(for: previousRow)] = minY - previousMinY
            }
            previousMinY = minY
            previousRow = row
            return true
        }
        // The last laid-out fragment has no next fragment to measure against:
        // stride = its own box height + the row gap.
        if let previousRow,
           let box = lastFragment?.layoutFragmentFrame.height,
           strideCache[strideKey(for: previousRow)] == nil
        {
            strideCache[strideKey(for: previousRow)] = box + Layout.rowSpacing
        }
    }

    private func computeParagraphStarts(_ text: String) -> [Int] {
        let ns = text as NSString
        var starts = [0]
        var search = 0
        while search < ns.length {
            let found = ns.range(
                of: "\n",
                options: [],
                range: NSRange(location: search, length: ns.length - search)
            )
            if found.location == NSNotFound { break }
            starts.append(found.location + 1)
            search = found.location + 1
        }
        return starts
    }

    func paragraphIndex(atOffset offset: Int) -> Int {
        guard !paragraphStarts.isEmpty else { return 0 }
        var low = 0
        var high = paragraphStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if paragraphStarts[mid] <= offset {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    private func paragraphIndex(at point: NSPoint) -> Int? {
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        guard let layoutManager = textLayoutManager,
              let fragment = layoutManager.textLayoutFragment(for: containerPoint)
        else { return nil }
        return paragraphIndex(for: fragment.rangeInElement.location)
    }

    /// Paragraph index containing a text location (used by the layout fragment).
    func paragraphIndex(for location: NSTextLocation) -> Int? {
        guard let manager = textLayoutManager?.textContentManager else { return nil }
        let offset = manager.offset(from: manager.documentRange.location, to: location)
        return paragraphIndex(atOffset: offset)
    }

    private func paragraphTitle(at index: Int) -> String? {
        guard index >= 0, index < paragraphStarts.count else { return nil }
        let ns = string as NSString
        let start = paragraphStarts[index]
        let end = index + 1 < paragraphStarts.count
            ? paragraphStarts[index + 1] - 1
            : ns.length
        guard end >= start else { return "" }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    /// The rows as they are in the text view right now: snapshot metadata plus
    /// the live paragraph titles. Structural changes always come back from a
    /// snapshot; only titles can differ locally.
    private func liveRows() -> [TaskRow] {
        let count = paragraphStarts.count
        guard count == rows.count + firstRowParagraph else {
            // Stale structure (a rebuild is about to arrive): use the snapshot.
            return rows
        }
        return rows.enumerated().map { index, row in
            var row = row
            row.title = paragraphTitle(at: index + firstRowParagraph) ?? row.title
            return row
        }
    }

    // MARK: - Edit translation

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        guard !isApplyingSnapshot else { return false }

        let replacement = replacementString ?? ""
        if hasMarkedText() {
            // Let the input method compose in the paragraph; the committed
            // text arrives through `textDidChange`.
            return true
        }

        if folded, replacement.contains("\n") { onUnfold?() }
        let edit = Edit(range: affectedCharRange, replacement: replacement)
        let caret = affectedCharRange.location + replacement.utf16.count
        switch translator.translate(rows: liveRows(), edit: edit, caret: caret) {
        case let .allowLocal(taskId):
            if pendingRename?.taskId != taskId {
                flushPendingRenameSoon()
            }
            lastLocalTaskID = taskId
            return true

        case let .dispatch(commands, caretAfter, expectedText):
            let pending = pendingRename
            pendingRename = nil
            renameTimer?.invalidate()
            renameTimer = nil
            DispatchQueue.main.async { [weak self] in
                self?.perform(
                    commands: commands,
                    caretAfter: caretAfter,
                    expectedText: expectedText,
                    pendingRename: pending
                )
            }
            return false
        }
    }

    func textDidChange(_ notification: Notification) {
        guard !isApplyingSnapshot else { return }
        // Typing on a line that is not a task yet must show its checkbox
        // now, not when the debounced create lands.
        overlay?.needsDisplay = true
        paragraphStarts = computeParagraphStarts(string)
        refreshHeight()
        guard !hasMarkedText() else { return }

        guard let taskId = lastLocalTaskID,
              let index = rows.firstIndex(where: { $0.taskId == taskId }),
              let title = paragraphTitle(at: index + firstRowParagraph)
        else { return }
        scheduleRename(taskId: taskId, title: title)
    }

    func textDidEndEditing(_ notification: Notification) {
        flushPendingRename()
    }

    private func scheduleRename(taskId: String, title: String) {
        pendingRename = (taskId, title)
        renameTimer?.invalidate()
        renameTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingRename()
            }
        }
    }

    /// Runs a structural decision (possibly with the pending local `Rename`
    /// folded into the same batch so it is one undo step).
    private func perform(
        commands: [Command],
        caretAfter: Int,
        expectedText: String,
        pendingRename pending: (taskId: String, title: String)?
    ) {
        var all = commands
        if let pending {
            // Owner rule (2026-12-12): the pending rename is stored by
            // TaskId; resolve the fresh SectionId right before the dispatch.
            let row = fetchRows().first(where: { $0.taskId == pending.taskId })
            let skip = row.map { row in
                all.contains(where: { command in
                    if case let .rename(id, _) = command { return id == row.id }
                    return false
                })
            } ?? false
            if let row, !skip {
                all.insert(.rename(id: row.id, title: pending.title), at: 0)
            }
        }

        do {
            try store.dispatch(all)
        } catch {
            NSSound.beep()
            store.reloadAll()
            return
        }

        // The board redraws its columns inside `dispatch`; the pane hears of
        // it only later, so the caret below would be set in the old text
        // (one line behind: the hint sat on the wrong row, owner 2026-12-12).
        if isPage { apply(rows: fetchRows()) }

        #if DEBUG
        // `Toggle` is the one command whose text prediction the translator
        // cannot make: with `auto_move_done` on, Rust moves a toggled
        // top-level task out of this column, so the snapshot text legitimately
        // differs from the translator's unchanged text. Every other command
        // is checked.
        if !all.contains(where: { if case .toggle = $0 { return true }; return false }),
           string != expectedText
        {
            NSLog(
                "EditTranslator expectedText mismatch in %@: expected %@, got %@",
                String(describing: column),
                expectedText.debugDescription,
                string.debugDescription
            )
        }
        #endif

        setCaret(caretAfter)
    }

    // MARK: - Structural keys

    override func keyDown(with event: NSEvent) {
        // ⇧↩: a new line inside the task, not a new task. U+2028 breaks the
        // line without ending the paragraph a task is.
        if event.keyCode == 36, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
           !hasMarkedText(), caretRow != nil
        {
            insertText("\u{2028}", replacementRange: selectedRange())
            return
        }
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = Int(event.keyCode)
        let character = event.charactersIgnoringModifiers?.lowercased()

        // ← with nothing before the caret: the same way out, to the title's end.
        if key == 123, !isPage, !picksRows, flags.isDisjoint(with: [.command, .shift, .option, .control]),
           selectedRange() == NSRange(location: 0, length: 0), let onUpOut
        {
            return onUpOut(.greatestFiniteMagnitude)
        }
        if key == 126, !isPage, !picksRows, flags.isDisjoint(with: [.command, .shift, .option, .control]),
           selectedRange().length == 0, let window, let onUpOut
        {
            let caret = window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil))
            if convert(caret, from: nil).midY < textContainerOrigin.y + Typography.taskLineHeight {
                return onUpOut(caret.minX)
            }
        }
        if flags.contains(.command), character == "z" {
            performUndo(redo: flags.contains(.shift))
            return
        }
        // ⌘ with an arrow throws the task around the board (owner
        // 2026-12-12): up and down in its column, left and right between
        // columns.
        if !isPage || picksRows, flags.contains(.command), flags.isDisjoint(with: [.shift, .option, .control]),
           (123...126).contains(key)
        {
            if picksRows {
                movePicked(key)
                return
            }
            switch key {
            case 123, 124:
                let index = column.index + (key == 123 ? -1 : 1)
                if ColumnId.all.indices.contains(index) { performMove(to: ColumnId.all[index]) }
            default:
                performStep(down: key == 125)
            }
            return
        }
        if blockKey(event) { return }
        if key == 48 {
            // Indenting a scattered pick has no one meaning.
            if !BlockPick.ids.isEmpty { return NSSound.beep() }
            keepingPicked { performIndent(outdent: flags.contains(.shift)) }
            return
        }
        // Typing goes back to the text.
        if !flags.contains(.command) { clearPick() }
        super.keyDown(with: event)
    }

    /// The task under the caret, with its subtasks, swaps places with its
    /// neighbour; the caret stays where it was in the text.
    private func performStep(down: Bool) {
        flushPendingRename()
        let caret = selectedRange().location
        let paragraph = paragraphIndex(atOffset: caret)
        let index = paragraph - firstRowParagraph
        guard rows.indices.contains(index) else { return }
        let within = caret - paragraphStarts[paragraph]
        let taskId = rows[index].taskId
        let roots = rows.filter { $0.depth == 0 }
        guard let root = rows[...index].lastIndex(where: { $0.depth == 0 }),
              let place = roots.firstIndex(where: { $0.taskId == rows[root].taskId }),
              down ? place + 1 < roots.count : place > 0
        else { return }
        let before: String? = down
            ? (place + 2 < roots.count ? roots[place + 2].id : nil)
            : roots[place - 1].id
        slide(roots[place].taskId) {
            do {
                try store.dispatch([.place(id: roots[place].id, to: column, parent: nil, before: before)])
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
            apply(rows: fetchRows())
        }
        guard let row = rows.firstIndex(where: { $0.taskId == taskId }) else { return }
        setSelectedRange(NSRange(location: paragraphStarts[row + firstRowParagraph] + within, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    private func performIndent(outdent: Bool) {
        flushPendingRename()
        let selection = selectedRange()
        let decision = translator.indent(
            rows: liveRows(),
            selection: selection,
            outdent: outdent
        )
        run(decision)
    }

    private func performToggleDone() {
        flushPendingRename()
        let decision = translator.toggleDone(rows: liveRows(), selection: selectedRange())
        run(decision)
    }

    private func run(_ decision: Decision) {
        guard case let .dispatch(commands, caretAfter, expectedText) = decision else { return }
        perform(
            commands: commands,
            caretAfter: caretAfter,
            expectedText: expectedText,
            pendingRename: nil
        )
    }

    /// Undo/redo in the shared Rust stack. Public within the app target:
    /// `BoardView.performUndo(redo:)` routes the app-wide menu path here when
    /// this editor holds the focus.
    func performUndo(redo: Bool) {
        flushPendingRename()
        if isPage {
            do {
                try store.dispatch([redo ? .redo : .undo])
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
            return
        }
        // Owner rule (2026-12-12): references are TaskId-based. An undone
        // cross-column move recreates the section with a fresh SectionId, so
        // the row the undo brought back is matched by TaskId.
        let focus = currentFocus()
        let before = store.snapshot(column)
        do {
            try store.dispatch([redo ? .redo : .undo])
        } catch {
            NSSound.beep()
            store.reloadAll()
            return
        }
        let after = store.snapshot(column)
        // 1. The undo restored a task that was not in the column before:
        // focus it (its TaskId survived the move and the undo).
        let restored = after.first { row in
            !before.contains { $0.taskId == row.taskId }
        }
        // 2. The undo moved the focused task out of this column (⌘Z of a
        // cross-column move pressed in the target column): follow it by
        // TaskId to wherever it landed — owner фаза 3b, «⌘Z возвращает
        // задачу и фокус».
        let vanished = focus != nil
            && !after.contains { $0.taskId == focus?.taskId }
        // 3. The task under the caret survived the undo: keep the caret (and
        // its offset) inside that same task.
        // 4. Positional fallback (fresh SectionId, used within this command).
        if let restored {
            focusTask(taskId: restored.taskId)
        } else if let focus, vanished,
                  let target = boardView?.columnContaining(taskId: focus.taskId)
        {
            boardView?.focusTask(taskId: focus.taskId, in: target)
        } else if let focus,
                  after.contains(where: { $0.taskId == focus.taskId })
        {
            focusTask(taskId: focus.taskId, offset: focus.offset)
        } else if let changed = changedRow(before: before, after: after) {
            focusRow(changed)
        } else {
            clampSelection()
        }
    }

    private func changedRow(before: [TaskRow], after: [TaskRow]) -> String? {
        let common = min(before.count, after.count)
        for index in 0..<common where before[index] != after[index] {
            return after[index].id
        }
        if after.count > before.count, common < after.count {
            return after[common].id
        }
        if before.count > after.count {
            return common < after.count ? after[common].id : after.last?.id
        }
        return nil
    }

    private func focusRow(_ id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              index + firstRowParagraph < paragraphStarts.count
        else { return }
        setCaret(paragraphStarts[index + firstRowParagraph])
    }

    /// Focus a task by `TaskId` (owner rule 2026-12-12): the section may have
    /// been recreated by an undone move, the TaskId survives.
    private func focusTask(taskId: String, offset: Int = 0) {
        guard let index = rows.firstIndex(where: { $0.taskId == taskId }),
              index + firstRowParagraph < paragraphStarts.count
        else { return }
        let titleLength = (rows[index].title as NSString).length
        setCaret(
            paragraphStarts[index + firstRowParagraph] + min(offset, titleLength)
        )
    }

    /// The hosting `BoardView` up the responder chain (`nil` in unit tests
    /// with a standalone editor). Coordinates cross-column focus.
    private var boardView: BoardView? {
        var view: NSView? = superview
        while let current = view {
            if let board = current as? BoardView { return board }
            view = current.superview
        }
        return nil
    }

    // MARK: - Task menu (фаза 3b)

    /// The task(s) the current selection touches (shared touching rule with
    /// the translator's `toggleDone`); empty when the caret is on the
    /// Backlog placeholder line.
    private var touchedRows: [TaskRow] {
        let ids = translator.touchedTaskIds(rows: liveRows(), selection: selectedRange())
        return ids.compactMap { id in rows.first { $0.id == id } }
    }

    @objc func menuToggleDone(_ sender: NSMenuItem?) {
        performToggleDone()
    }

    @objc func menuIndentRight(_ sender: NSMenuItem?) {
        performIndent(outdent: false)
    }

    @objc func menuIndentLeft(_ sender: NSMenuItem?) {
        performIndent(outdent: true)
    }

    @objc func menuMoveTo(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? ColumnId else { return }
        performMove(to: target)
    }

    /// Tag 0 = previous column (⌘⌥←), tag 1 = next (⌘⌥→). Out-of-range moves
    /// are impossible: the item is disabled at the board edges.
    @objc func menuMoveToNeighbor(_ sender: NSMenuItem) {
        let offset = sender.tag == 0 ? -1 : 1
        let index = column.index + offset
        guard ColumnId.all.indices.contains(index) else { return }
        performMove(to: ColumnId.all[index])
    }

    /// «Добавить картинку…»: pick an image file for the task under the caret.
    @objc func menuAddImage(_ sender: NSMenuItem?) {
        guard let id = translator.touchedTaskIds(rows: liveRows(), selection: selectedRange()).first
        else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        addImages(paths: panel.urls.map(\.path), to: id)
    }

    /// Imports the files into the task; the core refuses anything that is not
    /// an image, which beeps and leaves the task as it was.
    private func addImages(paths: [String], to id: String) {
        flushPendingRename()
        for path in paths {
            do {
                try store.dispatch([.addImage(id: id, path: path)])
            } catch {
                NSSound.beep()
            }
        }
    }

    /// A plain text view disables «Вставить» for a picture, so ⌘V never
    /// reached `paste(_:)`.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)),
           Clipboard.board.availableType(from: [.png, .tiff, .fileURL]) != nil
        {
            return true
        }
        if item.action == #selector(copy(_:)), copiesCaretTask { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// ⌘V with an image (or image files) on the pasteboard adds it to the
    /// task under the caret; anything else pastes as text.
    override func paste(_ sender: Any?) {
        if !hasMarkedText(), BlockClipboard.isCurrent, !(isPage && (picksRows ? pickedRoots.isEmpty : caretRow == 0)) {
            flushPendingRename()
            let row = (picksRows ? pickedRoots.last : nil) ?? caretRow.map { rows[$0] }
            do {
                try BlockClipboard.paste(after: row, in: column, store: store)
            } catch {
                NSSound.beep()
                store.reloadAll()
            }
            return
        }
        guard !hasMarkedText(),
              let id = translator.touchedTaskIds(rows: liveRows(), selection: selectedRange()).first,
              let files = TaskImages.pasteboardImageFiles(Clipboard.board)
        else {
            super.paste(sender)
            return
        }
        addImages(paths: files.paths, to: id)
        files.cleanup()
    }

    /// A text selection deletes like ⌫ over it; an empty selection deletes
    /// the task under the caret outright.
    @objc func menuDelete(_ sender: NSMenuItem?) {
        flushPendingRename()
        let selection = selectedRange()
        if selection.length == 0 {
            let ids = translator.touchedTaskIds(rows: liveRows(), selection: selection)
            guard !ids.isEmpty else { return }
            let firstIndex = rows.firstIndex { ids.contains($0.id) } ?? 0
            do {
                try store.dispatch([.delete(ids: ids)])
            } catch {
                NSSound.beep()
                store.reloadAll()
                return
            }
            // The caret goes to the end of the task above (or the start of
            // the one that took the deleted place), never onto an empty line
            // without a task (owner bug 2026-12-12).
            let target = firstIndex > 0 ? firstIndex - 1 : 0
            if target < rows.count, target + firstRowParagraph < paragraphStarts.count {
                let start = paragraphStarts[target + firstRowParagraph]
                let length = firstIndex > 0 ? (rows[target].title as NSString).length : 0
                setCaret(start + length)
            }
            return
        }
        let decision = translator.translate(
            rows: liveRows(),
            edit: Edit(range: selection, replacement: ""),
            caret: selection.location
        )
        run(decision)
    }

    /// «Переместить в» / neighbor move: one `Move` command, then the focus
    /// and the scroll go to the target column on the moved task (owner
    /// фаза 3b), matched by TaskId.
    private func performMove(to target: ColumnId) {
        flushPendingRename()
        guard let taskId = touchedRows.first?.taskId else { return }
        performTransfer(to: target, taskId: taskId)
    }

    /// Board coordination: focus this editor on a task by TaskId (the column
    /// view is already showing the fresh snapshot) and scroll it into view.
    func focusTaskFromBoard(taskId: String) {
        guard rows.contains(where: { $0.taskId == taskId }) else { return }
        window?.makeFirstResponder(self)
        focusTask(taskId: taskId)
        scrollRangeToVisible(selectedRange())
    }

    /// The caret on the «new task» line (the top of the first column).
    func focusNewTask() {
        window?.makeFirstResponder(self)
        setCaret(0)
    }

    // MARK: - Menu validation

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let taskActions: Set<Selector> = [
            #selector(menuToggleDone(_:)),
            #selector(menuIndentRight(_:)),
            #selector(menuIndentLeft(_:)),
            #selector(menuMoveTo(_:)),
            #selector(menuMoveToNeighbor(_:)),
            #selector(menuAddImage(_:)),
            #selector(menuDelete(_:)),
            #selector(menuDuplicate(_:)),
        ]
        // The menu asks here, not `validateUserInterfaceItem`.
        if menuItem.action == #selector(paste(_:)),
           Clipboard.board.availableType(from: [.png, .tiff, .fileURL]) != nil
        {
            return true
        }
        if menuItem.action == #selector(copy(_:)), copiesCaretTask { return true }
        guard let action = menuItem.action, taskActions.contains(action) else {
            return super.validateMenuItem(menuItem)
        }
        // The task commands belong to the focused editor.
        guard window?.firstResponder === self else { return false }
        // Owner correction (2026-12-12): the indent items must not fire while
        // an input method composes marked text — the composition belongs to
        // the title, not to the structure.
        let isIndent = action == #selector(menuIndentRight(_:))
            || action == #selector(menuIndentLeft(_:))
        if isIndent, hasMarkedText() {
            return false
        }
        guard !touchedRows.isEmpty else { return false }
        // A page does not move its task across the board.
        if isPage, action == #selector(menuMoveTo(_:)) || action == #selector(menuMoveToNeighbor(_:)) {
            return false
        }

        switch action {
        case #selector(menuMoveTo(_:)):
            return (menuItem.representedObject as? ColumnId) != column
        case #selector(menuMoveToNeighbor(_:)):
            let index = column.index
            return menuItem.tag == 0 ? index > 0 : index < ColumnId.all.count - 1
        default:
            return true
        }
    }

    /// Phase 3b: the same task items on a right-click. The native text view
    /// first places the selection under the click, so the items validate
    /// against the clicked task. The settings checkbox stays in the main
    /// «Задача» menu only (owner correction, 2026-12-12).
    override func menu(for event: NSEvent) -> NSMenu? {
        let native = super.menu(for: event)
        guard event.type == .rightMouseDown else { return native }
        let menu = NSMenu()
        for item in TaskMenu.makeTaskItems(target: self) {
            menu.addItem(item)
        }
        if let item = TaskMenu.makeSpaceItem(store: store, from: column, target: self) {
            menu.insertItem(item, at: menu.items.count - 2)
        }
        return menu
    }

    // MARK: - Selection / caret

    private func currentFocus() -> (taskId: String, offset: Int)? {
        guard window?.firstResponder === self else { return nil }
        let selection = selectedRange()
        let paragraph = paragraphIndex(atOffset: selection.location)
        guard paragraph >= firstRowParagraph,
              paragraph - firstRowParagraph < rows.count
        else { return nil }
        let index = paragraph - firstRowParagraph
        return (rows[index].taskId, max(0, selection.location - paragraphStarts[paragraph]))
    }

    func setCaret(_ offset: Int, reveal: Bool = true) {
        let length = (string as NSString).length
        let clamped = min(max(offset, 0), length)
        setSelectedRange(NSRange(location: clamped, length: 0))
        if reveal, window?.firstResponder === self {
            scrollRangeToVisible(selectedRange())
        }
    }

    /// Stress-probe shim: the same behavior as the private `setCaret`, so
    /// `--stress` can measure the app's post-dispatch caret path.
    #if DEBUG
    func setCaretForProbe(_ offset: Int) {
        setCaret(offset)
    }

    /// Stress-probe shim: mirrors the private `performUndo` (⌘Z path).
    func performUndoForProbe(redo: Bool) {
        performUndo(redo: redo)
    }

    /// Stress-probe shim: mirrors the private `focusTask` for the undo path.
    func focusTaskForProbe(_ taskId: String) {
        focusTask(taskId: taskId)
    }
    #endif

    private func clampSelection() {
        let length = (string as NSString).length
        let selection = selectedRange()
        if selection.location > length || selection.location + selection.length > length {
            setSelectedRange(
                NSRange(location: min(selection.location, length), length: 0)
            )
        }
    }

    // MARK: - Mouse

    // MARK: - Quick Look

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.attach(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        PicturePreview.shared.detach(panel)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // The note's badge opens it in a window of its own.
        if event.modifierFlags.intersection([.command, .option, .shift]).isEmpty, let index = row(at: point),
           noteZone(index)?.contains(point) == true
        {
            flushPendingRename()
            NotificationCenter.default.post(name: NoteWindows.open, object: rows[index].taskId)
            return
        }
        // ⌘ picks tasks one by one.
        if event.modifierFlags.contains(.command), let index = row(at: point) {
            togglePick(index)
            return
        }
        // ⌥ opens the task in the panel; ⌥ and pull carries a copy.
        if !isPage, event.modifierFlags.contains(.option), let index = row(at: point) {
            if startsDrag(event) {
                onDragTask?(rows[index].taskId, event)
            } else {
                commandHover = (index, false)
                onTaskTap?(rows[index].id)
            }
            return
        }
        // In a page ⌥ opens the subtask's own note (owner 2026-12-20). The
        // first row is the page's task itself.
        if isPage, event.modifierFlags.contains(.option), let index = row(at: point), index > 0 {
            onOpenRow?(rows[index].taskId)
            return
        }
        // Any other press off the plates drops that pick.
        if !BlockPick.ids.isEmpty, checkboxRow(at: point) == nil,
           !selectionPlates().contains(where: { $0.contains(point) })
        {
            clearPick()
        }
        if let row = checkboxRow(at: point) {
            if !isPage, let index = rows.firstIndex(where: { $0.id == row.id }), startsDrag(event) {
                onDragTask?(rows[index].taskId, event)
                return
            }
            tick(row)
            return
        }

        // Picked tasks are pulled by their plates.
        if !isPage, event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.shift, .command, .option]),
           picksRows, selectionPlates().contains(where: { $0.contains(point) }),
           let index = row(at: point)
        {
            if startsDrag(event) {
                onDragTask?(rows[index].taskId, event)
            } else {
                window?.makeFirstResponder(self)
                clearPick()
                setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            }
            return
        }

        // A picture drags its task; a double click looks at it.
        if let index = pictureRow(at: point) {
            if startsDrag(event) {
                if !isPage { onDragTask?(rows[index].taskId, event) }
            } else {
                window?.makeFirstResponder(self)
                if event.clickCount == 2 {
                    let hit = pictureSet(at: point)
                    PicturePreview.shared.show(paths: rows[index].images, at: hit?.index ?? 0, from: self)
                }
            }
            return
        }

        // The badge opens the note.
        if let index = rows.indices.first(where: { noteZone($0)?.contains(point) == true }) {
            onTaskTap?(rows[index].id)
            return
        }

        let hitParagraph = paragraphIndex(at: point) ?? -1
        let hitTask = hitParagraph >= firstRowParagraph
            && hitParagraph - firstRowParagraph < rows.count
        super.mouseDown(with: event)
        // The inspector opens on ⌥-click only (owner decision; phase 4d:
        // a double click is the native word selection — no column rebuild,
        // no scroll change, no inspector). A single click places the cursor,
        // a checkbox click toggles (above).
        if inspectorTapOpens(on: event, hitTask: hitTask) {
            onTaskTap?(rows[hitParagraph - firstRowParagraph].id)
        }
    }

    /// Pure tap decision (unit-tested): the inspector opens on ⌥-click on a
    /// task. A double click is the native word selection instead.
    func inspectorTapOpens(on event: NSEvent, hitTask: Bool) -> Bool {
        hitTask && event.modifierFlags.contains(.option)
    }

    private func checkboxRow(at point: NSPoint) -> TaskRow? {
        guard let layoutManager = textLayoutManager else { return nil }
        if isPage, !titleCheckPinned, !rows.isEmpty,
           checkboxRect(0, lineTop: textContainerOrigin.y, originX: textContainerOrigin.x)
           .insetBy(dx: -6, dy: -6).contains(point)
        {
            return rows[0]
        }
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        guard let fragment = layoutManager.textLayoutFragment(for: containerPoint),
              let paragraph = paragraphIndex(for: fragment.rangeInElement.location),
              paragraph >= firstRowParagraph
        else { return nil }
        let index = paragraph - firstRowParagraph

        let rect = checkboxRect(
            index, lineTop: textContainerOrigin.y + fragment.layoutFragmentFrame.minY,
            originX: textContainerOrigin.x
        )
        // Wider than the box, and short of the text beside it.
        return rect.insetBy(dx: -6, dy: -6).contains(point) ? rows[index] : nil
    }

    // MARK: - Decoration

    private func checkboxRect(_ index: Int, lineTop: CGFloat, originX: CGFloat) -> CGRect {
        // The page's box: left of the title, on its first line.
        if isTitleRow(index) {
            return CGRect(
                x: originX + boxLead, y: lineTop + (lineHeight(index) - Self.iconSize) / 2,
                width: Self.iconSize, height: Self.iconSize
            )
        }
        let size = Layout.rowCheckboxSize
        let depth = CGFloat(visualDepth(index))
        return CGRect(
            x: originX + checkboxLead + depth * Layout.nestingStep,
            y: lineTop + (lineHeight(index) - size) / 2,
            width: size, height: size
        )
    }

    /// How far above the properties' room's end the tear line runs: midway
    /// between the last property and the note.
    private static let tearLift: CGFloat = 3.5

    /// The dotted line under the properties and over «Подзадачи», as a
    /// tear-off sheet's, from one edge of the page to the other
    /// (owner 2026-12-23).
    private func drawTearLine(y: CGFloat) {
        let sheet = enclosingScrollView?.documentView
        let span = sheet.map { convert($0.bounds, from: $0) } ?? bounds
        let path = NSBezierPath()
        // At both ends 6 pt of clear room, a touch more than between two
        // dots; the step gives a little so that a whole number of them fits (owner
        // 2026-12-23).
        let from = span.minX + 7, run = span.width - 14
        let step = run / max((run / 6).rounded(), 1)
        path.move(to: NSPoint(x: from, y: y))
        // A hair more, or the last dot, right on the end, is left out.
        path.line(to: NSPoint(x: from + run + 0.1, y: y))
        path.lineWidth = 2
        path.lineCapStyle = .round
        path.setLineDash([0, step], count: 2, phase: 0)
        Palette.divider.setStroke()
        path.stroke()
    }

    private static let badgeSize = NSSize(width: 19, height: 15)

    /// Where the plate answers the pointer: well beyond its own edges.
    func noteZone(_ index: Int) -> NSRect? {
        noteBadge(index)?.insetBy(dx: -9, dy: -9)
    }

    /// Tasks whose sheet is in the air: their plate is not drawn in place, and
    /// a change meanwhile waits for the sheet to finish.
    private var noteFlying: Set<String> = []

    private func land(_ newRows: [TaskRow]) {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let had = Dictionary(rows.map { ($0.taskId, $0.hasNote) }, uniquingKeysWith: { a, _ in a })
        let changed = newRows.filter { had[$0.taskId] != nil && had[$0.taskId] != $0.hasNote && !noteFlying.contains($0.taskId) }
        guard !changed.isEmpty else { return }
        noteFlying.formUnion(changed.map(\.taskId))
        // A plate that goes is let go while it still stands: a turn of the run
        // loop later, a frame without either of them had already shown.
        for row in changed where !row.hasNote { sail(row.taskId, arrives: false) }
        // Once the rows are in and laid out, a new plate has its place.
        DispatchQueue.main.async { [weak self] in
            for row in changed where row.hasNote { self?.sail(row.taskId, arrives: true) }
            self?.redrawDecorations()
        }
    }

    private func sail(_ id: String, arrives: Bool) {
        guard let overlay, let index = rows.firstIndex(where: { $0.taskId == id }), let rect = plateRect(index) else {
            noteFlying.remove(id)
            return
        }
        orbits.removeValue(forKey: id)?.removeFromSuperview()
        let done: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            // Written or wiped while it flew: only now does the next one go.
            if let row = rows.first(where: { $0.taskId == id }), row.hasNote != arrives {
                sail(id, arrives: row.hasNote)
            } else {
                noteFlying.remove(id)
                syncOrbits()
            }
            self.redrawDecorations()
        }
        if arrives {
            NoteLanding.fly(to: rect, in: overlay, done: done)
        } else {
            NoteLanding.drop(from: rect, in: overlay, done: done)
        }
    }

    /// The badge of a task that has a note: a small page right after the last
    /// word of its title.
    func noteBadge(_ index: Int) -> NSRect? {
        rows.indices.contains(index) && rows[index].hasNote ? plateRect(index) : nil
    }

    /// Where a row's plate stands, note or no note.
    private func plateRect(_ index: Int) -> NSRect? {
        guard rows.indices.contains(index), !isTitleRow(index), let end = lineEnd(index) else { return nil }
        return NSRect(x: min(end.x + 6, bounds.width - Self.badgeSize.width - 4), y: end.y - Self.badgeSize.height / 2,
                      width: Self.badgeSize.width, height: Self.badgeSize.height)
    }

    /// Where a row's words end: x past the last one, y its line's middle.
    private func lineEnd(_ index: Int) -> NSPoint? {
        let paragraph = index + firstRowParagraph
        guard paragraph < paragraphStarts.count,
              let layoutManager = textLayoutManager,
              let content = layoutManager.textContentManager,
              let location = content.location(
                  content.documentRange.location, offsetBy: paragraphStarts[paragraph]
              ),
              let fragment = layoutManager.textLayoutFragment(for: location),
              let line = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 })
        else { return nil }
        return NSPoint(
            x: textContainerOrigin.x + fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX,
            y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY + line.typographicBounds.midY
        )
    }

    fileprivate func drawMarks(of fragment: NSTextLayoutFragment, at point: CGPoint, in context: CGContext) {
        guard let paragraph = paragraphIndex(for: fragment.rangeInElement.location) else { return }
        let index = paragraph - firstRowParagraph
        guard rows.indices.contains(index) else { return }
        let frame = fragment.layoutFragmentFrame
        context.saveGState()
        // The marks are measured in the editor's coordinates.
        context.translateBy(
            x: point.x - textContainerOrigin.x - frame.minX,
            y: point.y - textContainerOrigin.y - frame.minY
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawNoteBadge(index)
            drawAgentMark(index)
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }

    /// The paragraphs' own views draw the marks: when a mark changes they
    /// are the ones to redraw.
    private func redrawMarks() {
        func walk(_ view: NSView) {
            for sub in view.subviews where !(sub is DragStage) {
                if String(describing: type(of: sub)) == "_NSTextViewportElementView" {
                    sub.needsDisplay = true
                } else {
                    walk(sub)
                }
            }
        }
        walk(self)
    }

    /// The agent's sign after the words of a task it is at.
    private func drawAgentMark(_ index: Int) {
        guard AgentPresence.shows(rows[index].taskId), !isTitleRow(index), let at = lineEnd(index) else { return }
        shimmer(index)
        // With a note, the sign is in the middle of its sheet's ring.
        let id = rows[index].taskId
        if orbits[id] != nil || wantsOrbit(index) {
            signs.removeValue(forKey: id)?.removeFromSuperlayer()
            return
        }
        guard let ground = overlay?.layer else { return }
        let gap = 6 + (rows[index].hasNote ? Self.badgeSize.width + 5 : 0)
        let place = CGPoint(x: min(at.x + gap, bounds.width - 18) + 7.5, y: at.y)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let sign = signs[id] {
            sign.position = place
            return
        }
        let scale = (window?.backingScaleFactor ?? 2) * 2
        let sign = CALayer()
        sign.bounds = CGRect(x: 0, y: 0, width: 15, height: 15)
        sign.contents = AgentPresence.icon.layerContents(forContentsScale: scale)
        sign.contentsScale = scale
        sign.position = place
        ground.addSublayer(sign)
        sign.add(Motion.slow.eased.animation("position.x", from: place.x - 6, to: place.x), forKey: "arrive")
        signs[id] = sign
    }

    private var signs: [String: CALayer] = [:]

    /// The space swatch's shape, a touch smaller, with a text mark in it.
    private func drawNoteBadge(_ index: Int) {
        guard let rect = noteBadge(index), !noteFlying.contains(rows[index].taskId),
              orbits[rows[index].taskId] == nil, !wantsOrbit(index) else { return }
        // A search that found the note lights its plate.
        if store.noteMatches(rows[index]) {
            SoftSelection.found.setFill()
            NSBezierPath.smooth(rect, radius: 5).fill()
        }
        // A found note's rim and sign light up with its plate.
        let ink = store.noteMatches(rows[index]) ? SoftSelection.foundInk : .tertiaryLabelColor
        // Under the pointer: a light grey ground, and the top corner turns
        // down as a book's page does.
        let turned = noteFold[rows[index].taskId] ?? 0
        // The view is flipped: the top is minY.
        let edge = rect.insetBy(dx: 0.5, dy: 0.5)
        let cut = 4.5 + 3 * turned
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        // The very outline that lands, so nothing swaps when it does. Under
        // the pointer the top corner is pressed down onto the crease.
        let flat = NoteLanding.Pose()
        let rim = NSBezierPath()
        for (n, point) in NoteLanding.points(flat).enumerated() {
            var p = NSPoint(x: centre.x + point.x, y: centre.y - point.y)
            let over = (p.x - (edge.maxX - cut)) - (p.y - edge.minY)
            if over > 0 {
                p.x -= over / 2 * turned
                p.y += over / 2 * turned
            }
            n == 0 ? rim.move(to: p) : rim.line(to: p)
        }
        rim.close()
        rim.lineJoinStyle = .round
        // Paper is white, on a grey row too; under the pointer it darkens.
        if !store.noteMatches(rows[index]) {
            NSColor.textBackgroundColor.setFill()
            rim.fill()
        }
        if turned > 0 {
            NSColor.labelColor.withAlphaComponent(0.06 * turned).setFill()
            rim.fill()
        }
        ink.setStroke()
        rim.lineWidth = 1
        rim.stroke()
        if turned > 0.01 {
            let from = NSPoint(x: edge.maxX - cut, y: edge.minY), to = NSPoint(x: edge.maxX, y: edge.minY + cut)
            let inner = NSPoint(x: from.x, y: to.y)
            let leaf = NSBezierPath()
            leaf.move(to: from)
            leaf.line(to: NSPoint(x: inner.x, y: inner.y - 1.5))
            leaf.curve(to: NSPoint(x: inner.x + 1.5, y: inner.y),
                       controlPoint1: NSPoint(x: inner.x, y: inner.y - 0.5), controlPoint2: NSPoint(x: inner.x + 0.5, y: inner.y))
            leaf.line(to: to)
            leaf.lineWidth = 1
            ink.withAlphaComponent(ink.alphaComponent * turned).setStroke()
            leaf.stroke()
        }
        // The writing stays put; the turned corner cuts it.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if turned > 0.01 {
            let size = cut * turned
            let clip = NSBezierPath(rect: rect)
            clip.appendRect(NSRect(x: edge.maxX - size - 1, y: edge.minY, width: size + 1, height: size + 1))
            clip.windingRule = .evenOdd
            clip.addClip()
        }
        // In the plate's own ink, not the fading one the leaf left set.
        ink.setStroke()
        for line in NoteLanding.lines {
            let stroke = NSBezierPath()
            stroke.move(to: NSPoint(x: centre.x + line[0].x, y: centre.y - line[0].y))
            stroke.line(to: NSPoint(x: centre.x + line[line.count - 1].x, y: centre.y - line[line.count - 1].y))
            stroke.lineWidth = 1.1
            stroke.lineCapStyle = .round
            stroke.stroke()
        }
    }

    /// Draw the checkbox and the subtask tree line for one paragraph.
    /// `origin` is the paragraph's fragment origin in view coordinates.
    func drawTaskDecoration(
        paragraph index: Int, origin: CGPoint, textHeight: CGFloat = 0,
        in context: CGContext
    ) {
        let rowIndex = index - firstRowParagraph
        // A non-Backlog empty column has a single empty paragraph but no row.
        guard rowIndex < rows.count else { return }

        let isPlaceholder = rowIndex < 0
        let depth: CGFloat = isPlaceholder ? 0 : CGFloat(visualDepth(rowIndex))
        // The empty line under the caret shows the hint, and its checkbox
        // stays inactive like the placeholder's (owner 2026-12-12).
        let empty = !isPlaceholder
            && (paragraphTitle(at: index) ?? rows[rowIndex].title).isEmpty
        let hinted = empty && isCaretLine(index)
        // Any empty line keeps an inactive checkbox; the hint only under the
        // caret (owner 2026-12-12).
        let state: CheckboxState = isPlaceholder || empty
            ? .placeholder
            : (rows[rowIndex].done ? .checked : .unchecked)

        let rect = isPlaceholder
            ? CGRect(
                x: origin.x + checkboxLead,
                y: origin.y + (Typography.taskLineHeight - Layout.rowCheckboxSize) / 2,
                width: Layout.rowCheckboxSize, height: Layout.rowCheckboxSize
            )
            : checkboxRect(rowIndex, lineTop: origin.y, originX: origin.x)
        var frame = CheckboxMotion.Frame(state)
        if rowIndex >= 0 {
            // A box first seen under the caret was just typed into being.
            if !(titleCheckPinned && isTitleRow(rowIndex)) {
                frame = checkboxMotion.frame(
                    for: rows[rowIndex].taskId, state: state,
                    born: isCaretLine(index), redraw: self
                )
            }
        }
        if titleCheckPinned, rowIndex >= 0, isTitleRow(rowIndex) {
            // The pane draws it, above the scrolling page.
        } else if rowIndex >= 0, rows[rowIndex].id == liftedRow {
            // Its handle stands here while it is dragged.
        } else if rowIndex >= 0, isTitleRow(rowIndex) {
            drawEnlarged(rect, frame: frame, in: context)
        } else {
            drawCheckbox(rect, frame: frame, in: context)
        }
        if rowIndex >= 0 {
        }
        if rowIndex >= 0, isTitleRow(rowIndex), props != nil {
            drawTearLine(
                y: noteTop(titleTop: origin.y, textHeight: textHeight) - Self.noteGap - Self.tearLift
            )
        }
        if rowIndex >= 0, isTitleRow(rowIndex), !folded {
            drawTearLine(
                y: noteTop(titleTop: origin.y, textHeight: textHeight) + noteHeight + Self.subtasksRuleTop
            )
        }
        // A lifted row leaves its connector behind.
        if depth > 0, !hidesTree, rowIndex < 0 || rows[rowIndex].id != liftedRow {
            drawTreeLine(depth: depth, row: rowIndex, origin: origin, in: context)
        }
        if hinted {
            drawEmptyHint(
                x: origin.x + (isTitleRow(rowIndex) ? titleLead : textLead + depth * Layout.nestingStep),
                lineTop: origin.y,
                font: font(rowIndex), lineHeight: lineHeight(rowIndex)
            )
        }
        if rowIndex >= 0, !rows[rowIndex].images.isEmpty {
            // Selected: the outer ring takes the selection colour and the
            // images shake like iOS edit mode (owner 2026-12-12).
            let selected = paragraphIsWhollySelected(index) || isPicked(rowIndex)
            if selected { wantsWiggle = true }
            let dealing = shuffle(of: rows[rowIndex].taskId)
            // The same timer as the shake redraws the cards while they move.
            if dealing != nil { wantsWiggle = true }
            TaskImages.draw(
                paths: rows[rowIndex].images,
                at: CGPoint(
                    x: origin.x + textLead + depth * Layout.nestingStep,
                    y: origin.y + textHeight + Layout.imageGap
                ),
                background: Palette.windowBG,
                wiggle: selected ? CACurrentMediaTime() : nil,
                shuffle: dealing,
                lift: pictureLift,
                glass: glassPath(row: rowIndex),
                in: context
            )
        }
    }

    /// The connector of a row `depth` levels in, in the editor's x:
    /// from `startY` down to `centerY`, then right to the checkbox — round
    /// only on the branch's last row. Or, as lines alone, just the way down.
    func treePath(depth: CGFloat, startY: CGFloat, centerY: CGFloat, originX: CGFloat, last: Bool) -> CGPath? {
        let parentX = originX + Layout.treeLineXFromRow - Layout.listInnerPadX - (isPage ? 8 : 0)
            + (depth - 1) * Layout.nestingStep
        let endX = originX + checkboxLead + depth * Layout.nestingStep - 8
        // On whole pixels: the segments lie over one another, and soft edges
        // added up into what read as a second line.
        let half = Layout.treeLineWidth / 2
        let snapped = ((parentX - half) * 2).rounded() / 2 + half
        return Self.treePath(.current, parentX: snapped, endX: endX, startY: startY, centerY: centerY, last: last)
    }

    /// The shape itself; the settings draw their pictures with it too.
    static func treePath(
        _ style: TreeStyle, parentX: CGFloat, endX: CGFloat, startY: CGFloat, centerY: CGFloat, last: Bool
    ) -> CGPath? {
        let radius: CGFloat = 4
        // Every bare corner has the same short way down, the first child's too.
        let startY = style == .elbows ? centerY - 10 : startY
        guard centerY - startY > radius else { return nil }
        let path = CGMutablePath()
        if style == .off { return nil }
        if style == .dots {
            // A solid dot: filled, not stroked like the lines.
            path.addEllipse(in: CGRect(x: parentX - 2, y: centerY - 2, width: 4, height: 4))
            return path
        }
        path.move(to: CGPoint(x: parentX, y: startY))
        switch style {
        case .dots, .off:
            break
        case .lines:
            // Down to the last box's foot, 1 pt short of it.
            path.addLine(to: CGPoint(x: parentX, y: centerY + Layout.rowCheckboxSize / 2 - 1))
        case .corner where last, .elbows:
            // A continuous corner: it starts earlier than an arc of the same
            // radius and eases into the turn.
            let reach = min(radius * 1.6, centerY - startY, abs(endX - parentX))
            path.addLine(to: CGPoint(x: parentX, y: centerY - reach))
            path.addCurve(
                to: CGPoint(x: parentX + reach, y: centerY),
                control1: CGPoint(x: parentX, y: centerY - reach * 0.33),
                control2: CGPoint(x: parentX + reach * 0.33, y: centerY)
            )
            path.addLine(to: CGPoint(x: endX, y: centerY))
        case .corner:
            path.addLine(to: CGPoint(x: parentX, y: centerY))
            path.addLine(to: CGPoint(x: endX, y: centerY))
        }
        return path
    }

    /// The connector runs from just below the parent's first line to the
    /// child's line centre, then turns right and stops before the child
    /// checkbox (Sketch: Path AB20B530 — вертикаль 1 px с центром x=20 от
    /// края ряда; Path 2 334AE31F — скругление к чекбоксу подзадачи).
    private func drawTreeLine(
        depth: CGFloat,
        row index: Int,
        origin: CGPoint,
        in context: CGContext
    ) {
        let centerY = origin.y + Typography.taskLineHeight / 2
        // Path AB20B530: y=2.5 в Stack 2 (0,24) — 26.5 от верха текста
        // родителя, т.е. на 2.5 ниже низа первой строки.
        let treeLineTopOffset: CGFloat = 2.5
        // Same spacing rule as the attributed text: один зазор между всеми
        // строками (Layout.rowSpacing).
        let parentSpacing = Layout.rowSpacing
        let startY = parentFirstLineTop(of: index)
            .map { $0 + Typography.taskLineHeight + treeLineTopOffset }
            ?? (centerY - parentSpacing - Typography.taskLineHeight / 2
                + treeLineTopOffset)
        // Last of its branch: no sibling below before the branch closes.
        let level = Int(rows[index].depth)
        let next = rows[(index + 1)...].first { Int($0.depth) <= level }
        let last = next.map { Int($0.depth) < level } ?? true
        let shown = branch(into: index, start: startY)
        guard shown.length > 0, let path = treePath(
            depth: depth, startY: TreeStyle.current == .dots ? startY : shown.start, centerY: centerY, originX: origin.x, last: last
        ) else { return }

        var lineColor = Palette.treeLine
        effectiveAppearance.performAsCurrentDrawingAppearance {
            lineColor = Palette.opaqueTreeLine()
        }
        // Everything moves along the path (owner 2026-12-13): the turn into a
        // lit task runs back the way a moved branch runs out. Dots only fade.
        let box = path.boundingBoxOfPath
        let dots = TreeStyle.current == .dots
        // A bare corner is all turn, so all of it goes.
        let way = TreeStyle.current == .elbows ? 0
            : box.width > 1 ? max(box.height - 6, 0) / (box.height + box.width) : 1
        let length = shown.length * (way + (1 - way) * max(min(shown.inside, 1), 0))
        if isPage, dots {
            placeDot(rows[index].taskId, in: box, alpha: max(min(shown.inside, shown.length), 0))
            return
        }
        context.saveGState()
        context.setStrokeColor(lineColor.cgColor)
        context.setLineWidth(Layout.treeLineWidth)
        context.setLineCap(.round)
        if dots {
            context.setAlpha(max(min(shown.inside, shown.length), 0))
            context.addPath(path)
            context.setFillColor(lineColor.cgColor)
            context.fillPath()
        } else if length > 0 {
            context.addPath(length < 1 ? Path(path).trimmedPath(from: 0, to: length).cgPath : path)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// A page's dots, by task.
    private var blendDots: [String: CALayer] = [:]

    /// A page stands on the pane's material, where the board's opaque mix all
    /// but vanished: its dot blends with whatever is under it, as the grey of
    /// the pane's buttons does (owner 2026-12-23).
    private func placeDot(_ id: String, in box: CGRect, alpha: CGFloat) {
        guard let overlay else { return }
        overlay.wantsLayer = true
        overlay.layerUsesCoreImageFilters = true
        let dot = blendDots[id] ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dot.superlayer !== overlay.layer { overlay.layer?.addSublayer(dot) }
        dot.frame = overlay.convert(box, from: self)
        dot.cornerRadius = box.width / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.backgroundColor = Palette.treeLine.cgColor
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        dot.compositingFilter = dark ? "plusL" : "plusD"
        dot.opacity = Float(alpha)
        CATransaction.commit()
        blendDots[id] = dot
    }

    /// Dots whose row has no connector to draw any more.
    private func dropStaleDots() {
        for (id, dot) in blendDots {
            let row = rows.first { $0.taskId == id }
            if let row, row.depth > 0, row.id != liftedRow, !hidesTree, !folded, TreeStyle.current == .dots { continue }
            dot.removeFromSuperlayer()
            blendDots[id] = nil
        }
    }

    /// Top of the first text line of the nearest preceding task one level up.
    private func parentFirstLineTop(of index: Int) -> CGFloat? {
        guard index < rows.count else { return nil }
        let depth = Int(rows[index].depth)
        guard depth > 0 else { return nil }
        // A page's direct subtasks hang from the «Подзадачи» line.
        if isPage, depth == 1 {
            return noteTop() + noteHeight + Self.subtasksLabelTop
        }

        var parent = index - 1
        while parent >= 0, Int(rows[parent].depth) >= depth {
            parent -= 1
        }
        let parentParagraph = parent + firstRowParagraph
        guard parent >= 0,
              parentParagraph < paragraphStarts.count,
              let content = textLayoutManager?.textContentManager,
              let location = content.location(
                  content.documentRange.location,
                  offsetBy: paragraphStarts[parentParagraph]
              ),
              let fragment = textLayoutManager?.textLayoutFragment(for: location)
        else { return nil }
        return textContainerOrigin.y + fragment.layoutFragmentFrame.minY
    }


    private func drawCheckbox(
        _ rect: CGRect, frame: CheckboxMotion.Frame, in context: CGContext,
        radius: CGFloat = Layout.rowCheckboxRadius
    ) {
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: frame.scale, y: frame.scale)
        context.translateBy(x: -rect.midX, y: -rect.midY)
        if let from = frame.from, frame.progress < 1 {
            // A filled box fades in over the one under it; the bare frame
            // of an empty line crosses with it.
            let bare = from == .placeholder || frame.state == .placeholder
            let leaving = frame.state != .checked && from == .checked
            if leaving {
                drawCheckbox(rect, state: frame.state, in: context, radius: radius)
                context.setAlpha(1 - frame.progress)
                drawCheckbox(rect, state: from, in: context, radius: radius)
            } else {
                context.setAlpha(bare ? 1 - frame.progress : 1)
                drawCheckbox(rect, state: from, in: context, radius: radius)
                context.setAlpha(frame.progress)
                drawCheckbox(rect, state: frame.state, tick: frame.tick, in: context, radius: radius)
            }
        } else {
            drawCheckbox(rect, state: frame.state, tick: frame.tick, in: context, radius: radius)
        }
        context.restoreGState()
    }

    private func drawCheckbox(
        _ rect: CGRect,
        state: CheckboxState,
        tick: CGFloat = 1,
        in context: CGContext,
        radius: CGFloat = Layout.rowCheckboxRadius
    ) {
        // The one square drawing, shared with the pane and the bar.
        CheckboxView.drawSquare(
            in: rect, state: state, tick: tick,
            flipped: true, appearance: effectiveAppearance, in: context, radius: radius
        )
    }


    // CUSTOM-VIEW: AppKit has no control for a per-task checkbox and subtask
    // tree line inside a text line, and `NSTextView` has no placeholder
    // string. Both are painted over the text container: decorations for the
    // visible paragraphs, then the Backlog placeholder label.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        overlay?.setNeedsDisplay(dirtyRect)
        // Scrolling laid out more fragments: refine the height estimate so
        // the scrollbar thumb approaches its exact size (no forced layout).
        recordStrides()
        refreshHeight()
    }

    /// Created in `configure()`; `nil` while `NSTextView.init` runs.
    private var overlay: DecorationOverlay?

    /// Keep the overlay the topmost subview: TextKit adds its own content and
    /// selection views lazily.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        hushTextHighlight()
        if let overlay, subview !== overlay, !(subview is DragStage), !(subview is RowHighlight), overlay.superview === self {
            // Never over a drag's pictures: the rows under them would show
            // through as stray boxes and branches.
            if let stage = subviews.first(where: { $0 is DragStage }) {
                addSubview(overlay, positioned: .below, relativeTo: stage)
            } else {
                addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        overlay?.setNeedsDisplay(invalidRect)
    }

    override var needsDisplay: Bool {
        didSet { if needsDisplay { redrawDecorations() } }
    }

    /// Where the empty line after the last "\n" starts, in the text
    /// container: below the previous paragraph's text and its spacing. It
    /// has no layout fragment of its own.
    private func emptyLastLineTop() -> CGFloat? {
        guard !string.isEmpty, string.hasSuffix("\n"), let layoutManager = textLayoutManager else { return nil }
        var last: NSTextLayoutFragment?
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.endLocation, options: [.reverse]
        ) { fragment in
            last = fragment
            return false
        }
        let paragraph = paragraphIndex(atOffset: (string as NSString).length)
        guard let last, paragraphIndex(for: last.rangeInElement.location) != paragraph else { return nil }
        let previousRow = paragraph - 1 - firstRowParagraph
        let spacing: CGFloat = previousRow >= 0 && previousRow < rows.count
            ? spacingAfter(previousRow, in: rows)
            : Layout.rowSpacing
        return last.layoutFragmentFrame.minY + last.textHeight + spacing
    }

    /// TextKit 2 puts the caret of that empty line by the typing attributes
    /// of the moment it laid it out: after a launch it stood between two
    /// rows (owner 2026-12-13). Hold it where the row's box is drawn.
    private func pinEmptyLineCaret() {
        guard selectedRange().length == 0, selectedRange().location == (string as NSString).length,
              let lineTop = emptyLastLineTop(),
              let caret = subviews.first(where: { $0 is NSTextInsertionIndicator })
        else { return }
        let y = textContainerOrigin.y + lineTop
        if abs(caret.frame.minY - y) > 0.5 { caret.frame.origin.y = y }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        // Asked of the rows each time: a pick whose tasks went away (deleted,
        // unpicked from the panel) left the caret unseen until a relaunch.
        let color = picksOneByOne ? NSColor.clear : Palette.textPrimary
        if insertionPointColor != color { insertionPointColor = color }
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        pinEmptyLineCaret()
    }

    override func layout() {
        super.layout()
        pinEmptyLineCaret()
        placeProps()
        placeAddButton()
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.pinEmptyLineCaret() }
        let ok = super.becomeFirstResponder()
        overlay?.needsDisplay = true
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        // One selection in the app: it goes where the keys go.
        if ok, selectedRange().length > 0 {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        }
        overlay?.needsDisplay = true
        return ok
    }

    /// Set while painting when a selected task has images; drives the timer.
    private var wantsWiggle = false
    private var wiggle: Frames?

    func paragraphIsSelected(_ paragraph: Int) -> Bool {
        guard paragraph < paragraphStarts.count else { return false }
        let start = paragraphStarts[paragraph]
        let end = paragraph + 1 < paragraphStarts.count ? paragraphStarts[paragraph + 1] : (string as NSString).length
        let range = NSRange(location: start, length: max(end - start, 1))
        return selectedRanges.contains { value in
            let r = value.rangeValue
            return r.length > 0 && NSIntersectionRange(r, range).length > 0
        }
    }

    /// All of the task's text is inside the selection, not just a piece of
    /// it: only then do its pictures shake.
    func paragraphIsWhollySelected(_ paragraph: Int) -> Bool {
        guard paragraph < paragraphStarts.count else { return false }
        let start = paragraphStarts[paragraph]
        let end = paragraph + 1 < paragraphStarts.count
            ? paragraphStarts[paragraph + 1] - 1 : (string as NSString).length
        return selectedRanges.contains { value in
            let r = value.rangeValue
            return r.length > 0 && r.location <= start && NSMaxRange(r) >= max(end, start + 1)
        }
    }

    private func updateWiggleTimer() {
        if wantsWiggle, wiggle == nil {
            wiggle = Frames(rate: 60) { [weak self] in self?.overlay?.needsDisplay = true }
        } else if !wantsWiggle {
            wiggle?.stop()
            wiggle = nil
        }
    }

    /// A selection across tasks picks whole tasks: one soft continuous plate
    /// a row, accent in the key window and grey otherwise, instead of
    /// TextKit's ragged bands (owner 2026-12-13).
    var picksRows: Bool { picksText || picksOneByOne }

    private var picksText: Bool {
        let selection = selectedRange()
        let text = string as NSString
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return false }
        if text.substring(with: selection).contains("\n") { return true }
        // The whole of one title is the task itself.
        return !isPage && rows.indices.contains { titleRange($0) == selection }
    }

    private var plateFill: NSColor {
        let here = window?.firstResponder === self
            || !BlockPick.ids.isEmpty && window?.firstResponder is ColumnTextView
        return window?.isKeyWindow == true && here
            ? Palette.accent.withAlphaComponent(0.22)
            : .labelColor.withAlphaComponent(0.07)
    }

    func selectionPlates() -> [NSRect] {
        guard picksRows, let layoutManager = textLayoutManager,
              let content = layoutManager.textContentManager
        else { return [] }
        let plates: [NSRect] = rows.indices.compactMap { index in
            let paragraph = index + firstRowParagraph
            guard isPicked(index), paragraph < paragraphStarts.count,
                  let location = content.location(
                      content.documentRange.location, offsetBy: paragraphStarts[paragraph]
                  ),
                  let fragment = layoutManager.textLayoutFragment(for: location)
            else { return nil }
            // The same plate ⌥ hover shows (owner 2026-12-13).
            if !isPage { return rowArea(index) }
            clipsToBounds = false
            let x = textContainerOrigin.x + checkboxLead - 10
            let images = TaskImages.blockHeight(rows[index].images)
            return NSRect(
                x: x, y: textContainerOrigin.y + fragment.layoutFragmentFrame.minY - 4,
                width: bounds.width - x + 10,
                height: fragment.textHeight + images + 8
            )
        }
        guard isPage else { return plates }
        return plates.reduce(into: []) { merged, plate in
            if let last = merged.last, plate.minY <= last.maxY + 1 {
                merged[merged.count - 1] = last.union(plate)
            } else {
                merged.append(plate)
            }
        }
    }

    private var drawnPlates: [NSRect] = []

    /// Rows that wrap anew (the column narrows, a level changes) move the
    /// plates under them, and AppKit repaints only the letters: a plate
    /// would be left standing where its row was.
    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        if selectionPlates() != drawnPlates { needsDisplay = true }
        // The play glass is a view over a picture: it moves with the layout.
        setNeedsGlass()
        syncOpenCard(animated: false)
        // The ⌥ fill is a view of its own: it stays with its task.
        if let highlight, let area = rowArea(highlight.row), highlight.frame != area {
            highlight.frame = area
        }
    }

    /// TextKit's own highlight never shows: the plates and `SoftSelection`
    /// stand for it.
    fileprivate func hushTextHighlight() { SoftSelection.hush(self) }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        plateFill.setFill()
        drawnPlates = selectionPlates()
        for plate in drawnPlates {
            if isPage {
                NSBezierPath.smooth(plate, radius: Layout.cardRadius).fill()
            } else {
                TaskImages.continuous(plate, Layout.cardRadius).fill()
            }
        }
        if !picksRows {
            SoftSelection.fill(SoftSelection.rects(self, selectedRange()), SoftSelection.ink(in: window))
        }
        drawFound()
        DispatchQueue.main.async { [weak self] in self?.lightFound() }
    }

    private var lit = ""

    /// The found letters go full white (black on a light window), so they
    /// read over the thin yellow.
    private func lightFound() {
        let query = store.filterText?.trimmingCharacters(in: .whitespaces) ?? ""
        let key = query.isEmpty ? "" : query + "\u{1}" + string
        guard key != lit else { return }
        lit = key
        SoftSelection.light(self, query)
    }

    /// What a search matched: its letters in yellow, the whole plate only
    /// when the whole title was typed.
    private func drawFound() {
        guard let query = store.filterText?.trimmingCharacters(in: .whitespaces), !query.isEmpty
        else { return }
        let ink = SoftSelection.found
        for (index, row) in rows.enumerated() {
            guard let range = titleRange(index) else { continue }
            if !isPage, row.title.compare(query, options: .caseInsensitive) == .orderedSame {
                if let area = rowArea(index) {
                    ink.setFill()
                    TaskImages.continuous(area, Layout.cardRadius).fill()
                }
                continue
            }
            var from = 0
            let title = row.title as NSString
            while from < title.length {
                let hit = title.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: title.length - from))
                guard hit.location != NSNotFound, NSMaxRange(hit) <= range.length else { break }
                SoftSelection.fill(
                    SoftSelection.rects(self, NSRange(location: range.location + hit.location, length: hit.length)), ink
                )
                from = NSMaxRange(hit)
            }
        }
    }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        overlay?.needsDisplay = true
        needsDisplay = true
        if !isApplyingSnapshot { syncTreeStates() }
        syncTypingAttributes()
        pinEmptyLineCaret()
        DispatchQueue.main.async { [weak self] in self?.pinEmptyLineCaret() }
    }

    /// Typing into an empty task (a new subtask after Return) must use that
    /// task's indent: the default depth-0 typing attributes put the first
    /// letter on top of the checkbox until the snapshot echo re-rendered the
    /// line (owner bug 2026-12-12).
    private func syncTypingAttributes() {
        guard !isApplyingSnapshot, let range = selectedRanges.first?.rangeValue,
              range.length == 0
        else { return }
        // Counted on the text as it stands: the selection moves before
        // `textDidChange`, and on the stale starts the caret at a title's end
        // fell into the next row and took its small font.
        let starts = computeParagraphStarts(string)
        let rowIndex = (starts.lastIndex { $0 <= range.location } ?? 0) - firstRowParagraph
        guard rowIndex >= 0, rowIndex < rows.count else {
            // A line without a task sits at the top level: keep no indent
            // from the task the caret just left (the caret drifted one step
            // right after the column's tasks were moved away).
            typingAttributes = attributes(forDepth: 0)
            return
        }
        let attributes = rowAttributes(rowIndex, in: rows)
        typingAttributes = attributes
    }

    fileprivate func paintDecorations(in dirtyRect: NSRect, context: CGContext) {
        wantsWiggle = false
        hushTextHighlight()
        defer {
            if focusOne, let first = rows.firstIndex(where: { $0.depth == 0 && !$0.done }) {
                Palette.contentBG.withAlphaComponent(0.65).setFill()
                let lit = first..<subtreeEnd(first)
                for index in rows.indices where !lit.contains(index) {
                    rowArea(index)?.fill(using: .sourceOver)
                }
            }
            // A search: what matched is yellow, the rest of its task steps back.
            if !isPage, store.filterText?.trimmingCharacters(in: .whitespaces).isEmpty == false {
                for index in rows.indices {
                    guard let area = rowArea(index) else { continue }
                    if !TaskFilter.matches(rows[index], store.filterText), !store.noteMatches(rows[index]) {
                        Palette.contentBG.withAlphaComponent(0.45).setFill()
                        area.fill(using: .sourceOver)
                    }
                }
            }
            let cut = BlockClipboard.cut
            if !isPage, !cut.isEmpty {
                Palette.contentBG.withAlphaComponent(0.6).setFill()
                var under: UInt32?
                for (index, row) in rows.enumerated() {
                    if let depth = under, row.depth <= depth { under = nil }
                    if under == nil, cut.contains(row.taskId) { under = row.depth }
                    if under != nil { rowArea(index)?.fill(using: .sourceOver) }
                }
            }
        }
        defer { updateWiggleTimer() }
        dropStaleDots()
        drawDecorations(in: dirtyRect, context: context)
        // TextKit 2 gives the last paragraph no layout fragment of its own
        // when it is empty (the text ends with "\n"): it is the extra line of
        // the previous fragment. An empty last TASK was therefore invisible
        // — no checkbox, no tree line (owner bug 2026-12-12, «рекурсивный
        // баг»). Draw that line from the extra line fragment: the row's own
        // decoration when it is a task, a plain checkbox under the caret
        // when it is not one yet.
        if let lineTop = emptyLastLineTop() {
            let length = (string as NSString).length
            let paragraph = paragraphIndex(atOffset: length)
            let origin = textContainerOrigin
            let rowIndex = paragraph - firstRowParagraph
            if rowIndex >= 0, rowIndex < rows.count {
                drawTaskDecoration(
                    paragraph: paragraph,
                    origin: CGPoint(x: origin.x, y: origin.y + lineTop),
                    textHeight: Typography.taskLineHeight,
                    in: context
                )
            } else if window?.firstResponder === self,
                      selectedRange().location == length, selectedRange().length == 0
            {
                let rect = CGRect(
                    x: origin.x + checkboxLead,
                    y: origin.y + lineTop + (Typography.taskLineHeight - Layout.rowCheckboxSize) / 2,
                    width: Layout.rowCheckboxSize, height: Layout.rowCheckboxSize
                )
                drawCheckbox(rect, state: .placeholder, in: context)
                drawEmptyHint(x: origin.x + textLead, lineTop: origin.y + lineTop)
            }
        }
        // An empty column has no layout fragment at all: the caret's line
        // still gets its checkbox while the column is focused.
        if string.isEmpty, !showsPlaceholder, window?.firstResponder === self {
            let origin = textContainerOrigin
            let rect = CGRect(
                x: origin.x + checkboxLead,
                y: origin.y + (Typography.taskLineHeight - Layout.rowCheckboxSize) / 2,
                width: Layout.rowCheckboxSize, height: Layout.rowCheckboxSize
            )
            drawCheckbox(rect, state: .placeholder, in: context)
            drawEmptyHint(x: origin.x + textLead, lineTop: origin.y)
        }
        drawPlaceholder(context: context)
    }

    private let checkboxMotion = CheckboxMotion()
    private let titleMotion = CheckboxMotion()

    /// The page's big checkbox is drawn by the pane and stays at the head of
    /// the note while the page scrolls.
    var titleCheckPinned = false

    /// A page's checkbox stands left of its title, as on the board and in
    /// the title's proportion (owner 2026-12-22).
    static let iconSize = Layout.pageCheckboxSize
    private var titleLead: CGFloat { titleStep ?? textStep }
    /// The title alone may stand off the line of words (see `DetailPaneView.titleStep`).
    var titleStep: CGFloat? = Layout.paneTitleStep
    /// The big checkbox from the signs' left edge (see `DetailPaneView.boxLead`).
    var boxLead = Layout.paneBoxLead
    /// From a sign to its words (see `DetailPaneView.textStep`).
    var textStep = Layout.paneTextStep
    /// The big checkbox shares the small signs' middle, so it stands this far
    /// out of their left edge; the page is as much wider on both sides.
    static let pageEdge = (Layout.titleCheckboxSize - Layout.checkboxSize) / 2
    /// The air above the title.
    private static let pageTop: CGFloat = 20

    override var textContainerOrigin: NSPoint {
        isPage ? NSPoint(x: Self.pageEdge, y: Self.pageTop) : super.textContainerOrigin
    }

    /// Where the big checkbox stands on the page, in the editor's own space.
    func titleCheckRect() -> NSRect? {
        guard isPage, !rows.isEmpty else { return nil }
        return checkboxRect(0, lineTop: textContainerOrigin.y, originX: textContainerOrigin.x)
    }

    var titleDone: Bool { rows.first?.done ?? false }

    /// The title as it stands in the editor now, so the folded header
    /// follows a rename before the next snapshot arrives.
    var pageTitle: String {
        guard isPage, let row = rows.first else { return "" }
        return paragraphTitle(at: firstRowParagraph) ?? row.title
    }

    /// The page's checkbox drawn square, by the pane that hosts it (owner
    /// 2026-12-21: the old board box is back, the glass circle is out).
    func drawTitleCheck(in rect: CGRect, view: NSView, context: CGContext) {
        guard isPage, let row = rows.first else { return }
        let empty = (paragraphTitle(at: firstRowParagraph) ?? row.title).isEmpty
        let frame = titleMotion.frame(
            for: row.taskId, state: empty ? .placeholder : (row.done ? .checked : .unchecked),
            born: false, redraw: view
        )
        drawEnlarged(rect, frame: frame, in: context)
    }

    /// The page's checkbox drawn square, by the pane that hosts it (owner

    /// The same checkbox, enlarged as a whole.
    private func drawEnlarged(_ rect: CGRect, frame: CheckboxMotion.Frame, in context: CGContext) {
        let scale = rect.width / Layout.checkboxSize
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        drawCheckbox(
            CGRect(x: 0, y: 0, width: Layout.checkboxSize, height: Layout.checkboxSize),
            frame: frame, in: context,
            radius: Layout.pageCheckboxRadius * Layout.checkboxSize / Layout.pageCheckboxSize
        )
        context.restoreGState()
    }

    func tickTitle() {
        guard let row = rows.first else { return }
        tick(row)
    }

    private func tick(_ row: TaskRow) {
        flushPendingRename()
        // A box of a picked task ticks every picked one.
        if let index = rows.firstIndex(where: { $0.id == row.id }), isPicked(index) {
            tickPicked(!row.done)
            return
        }
        do {
            // A ticked task glides to «Готово».
            var failure: Error?
            let toggle = { [store] in
                do { try store.dispatch([.toggle(id: row.id)]) } catch { failure = error }
            }
            if let onTick {
                onTick(row.taskId, toggle)
            } else {
                toggle()
            }
            if let failure { throw failure }
        } catch {
            NSSound.beep()
            store.reloadAll()
        }
    }

    /// Something is painted over the rows (focus, search, a cut).
    private var veiled: Bool {
        focusOne || !isPage && (!BlockClipboard.cut.isEmpty
            || store.filterText?.trimmingCharacters(in: .whitespaces).isEmpty == false)
    }

    private func drawDecorations(in dirtyRect: NSRect, context: CGContext) {
        guard let layoutManager = textLayoutManager,
              let content = layoutManager.textContentManager
        else { return }

        // Viewport layout: the fragments the text view drew are laid out;
        // enumerate only those (no `.ensuresLayout`, no full-document pass).
        let origin = textContainerOrigin
        let relativeRect = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let probe = CGPoint(x: 0, y: max(0, relativeRect.minY) + 1)
        let start = layoutManager.textLayoutFragment(for: probe)?.rangeInElement.location
            ?? content.documentRange.location

        _ = layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { [weak self] fragment in
            guard let self else { return false }
            let frame = fragment.layoutFragmentFrame
            // A subtask's line runs up to its parent, far above the row: past
            // the redrawn area go on to the end of the task.
            if frame.minY >= relativeRect.maxY {
                guard let paragraph = self.paragraphIndex(for: fragment.rangeInElement.location),
                      self.rows.indices.contains(paragraph - self.firstRowParagraph),
                      self.rows[paragraph - self.firstRowParagraph].depth > 0
                else { return false }
                self.drawTaskDecoration(
                    paragraph: paragraph,
                    origin: CGPoint(x: origin.x, y: origin.y + frame.minY),
                    textHeight: fragment.textHeight, in: context
                )
                return true
            }
            if frame.maxY >= relativeRect.minY,
               let paragraph = self.paragraphIndex(for: fragment.rangeInElement.location),
               paragraph >= self.firstRowParagraph,
               paragraph - self.firstRowParagraph < self.rows.count
            {
                self.drawTaskDecoration(
                    paragraph: paragraph,
                    origin: CGPoint(x: origin.x, y: origin.y + frame.minY),
                    textHeight: fragment.textHeight,
                    in: context
                )
            } else if frame.maxY >= relativeRect.minY,
                      let paragraph = self.paragraphIndex(for: fragment.rangeInElement.location),
                      paragraph >= self.firstRowParagraph,
                      paragraph - self.firstRowParagraph >= self.rows.count,
                      self.window?.firstResponder === self
            {
                // A line being typed that is not a task yet (the caret in an
                // empty column): show its checkbox right away.
                let rect = CGRect(
                    x: origin.x + self.checkboxLead,
                    y: origin.y + frame.minY + (Typography.taskLineHeight - Layout.rowCheckboxSize) / 2,
                    width: Layout.rowCheckboxSize, height: Layout.rowCheckboxSize
                )
                self.drawCheckbox(rect, state: .unchecked, in: context)
            }
            return true
        }
    }

    private func isCaretLine(_ paragraph: Int) -> Bool {
        guard window?.firstResponder === self else { return false }
        let range = selectedRange()
        return range.length == 0 && paragraphIndex(atOffset: range.location) == paragraph
    }

    /// Where `NSAttributedString.draw` actually puts the first baseline
    /// relative to the draw origin. `NSLayoutManager` lands it on an
    /// integral position — measured 15.0 for the 15 pt system font against
    /// `font.ascender` 14.502 — so the naive `baseline - ascender` left the
    /// hint text ~0.5 pt low against the rows' fragments, which correct
    /// against the real layout (owner 2026-12-13: rows vs hint ~0.35 pt).
    private func drawnBaselineOffset(_ string: NSAttributedString) -> CGFloat {
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        ))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let glyphs = layout.glyphRange(for: container)
        return layout.location(forGlyphAt: glyphs.location).y
    }

    /// «Что будем делать» on a line with no text at all (owner 2026-12-12).
    private func drawEmptyHint(
        x: CGFloat, lineTop: CGFloat,
        font: NSFont = .systemFont(ofSize: Typography.taskSize),
        lineHeight: CGFloat = Typography.taskLineHeight
    ) {
        // The rows ride 1 pt above the cap-height centre — the tab's bottom
        // compensation; the hint follows them (owner 2026-12-13).
        let baseline = lineTop + lineHeight / 2 + font.capHeight / 2 - 0.5
        let string = NSAttributedString(
            string: L10n.Task.placeholder,
            attributes: [.font: font, .foregroundColor: Palette.textPlaceholder]
        )
        string.draw(at: CGPoint(
            x: x, y: baseline - drawnBaselineOffset(string)
        ))
    }

    private func drawPlaceholder(context: CGContext) {
        guard showsPlaceholder else { return }

        let origin = textContainerOrigin
        let viewTop = origin.y + placeholderLineTop()
        let rect = CGRect(
            x: origin.x + checkboxLead,
            y: viewTop + (Typography.taskLineHeight - Layout.rowCheckboxSize) / 2,
            width: Layout.rowCheckboxSize,
            height: Layout.rowCheckboxSize
        )
        drawCheckbox(rect, state: .placeholder, in: context)

        let font = NSFont.systemFont(ofSize: Typography.placeholderSize)
        let lineHeight = Typography.placeholderLineHeight
        // The task rows centre the cap height on the line and ride 1 pt
        // above it (the tab's bottom compensation, owner 2026-12-13); the
        // old asc/desc box formula left the placeholder behind.
        let baseline = viewTop + lineHeight / 2 + font.capHeight / 2 - 0.5
        let label = NSAttributedString(
            string: L10n.Column.placeholder,
            attributes: [
                .font: font,
                .foregroundColor: Palette.textPlaceholder,
            ]
        )
        label.draw(at: CGPoint(
            x: origin.x + textLead,
            y: baseline - drawnBaselineOffset(label)
        ))
    }

    /// Top of the virtual Backlog line in text-container coordinates: the
    /// placeholder is the first paragraph, so the very top of the container.
    private func placeholderLineTop() -> CGFloat {
        0
    }
}


/// The fill under a task while ⌥ points at it.
private final class RowHighlight: NSView {
    var row = 0
    /// 0 hovered, 1 pressed, in between while it moves.
    var pressure: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.05 + 0.04 * pressure).setFill()
        TaskImages.continuous(bounds, Layout.cardRadius).fill()
    }
}

extension ColumnTextView: PictureHost {
    var selectedPictures: (paths: [String], index: Int)? { nil }
}

extension NSTextLayoutFragment {
    /// The height of the paragraph's own lines. The empty line after a final
    /// "\n" is laid out in the same fragment and belongs to the next row: with
    /// it, pictures dropped a line and the card covered the task below.
    var textHeight: CGFloat {
        textLineFragments.filter { $0.characterRange.length > 0 }
            .reduce(0) { $0 + $1.typographicBounds.height }
    }
}

import AppKit
import YattFFIBindings
import CherryUI

private enum Card {
    /// A column more as soon as its cards are this wide, three at the most: in
    /// the archive's window too. Never wider than `maxWidth`, whatever room is
    /// left, the row in the middle (owner 2026-12-23).
    static let minWidth: CGFloat = 176
    static let maxWidth: CGFloat = 220
    static let columns = 3
    static let spacing: CGFloat = 16
    static let inset: CGFloat = 24
    /// The first cards stand close at the bar, whole (owner 2026-12-23). An
    /// active window's bar draws no line, so nothing stands in for an edge
    /// hidden under it; the line is there only in an inactive one.
    static let underBar: CGFloat = 2
    /// The owner's pick (2026-12-23).
    static let radius: CGFloat = 16
    static let padding: CGFloat = 14
    /// Under the last words their line box already leaves some 5 pt of air, so
    /// this looks as deep as `padding` does above the plate.
    static let footPadding: CGFloat = 10
    static let cover: CGFloat = 72
    /// The space's plate, as big as a page's checkbox (owner 2026-12-22).
    static let chip = Layout.titleCheckboxSize
    /// The cut the sign makes in the cover, round itself.
    static let ring: CGFloat = 3
    /// One size for the whole card, the properties' (owner 2026-12-22).
    static var font: NSFont { .systemFont(ofSize: Typography.propSize) }
    /// The note and the foot, a step under the name (owner 2026-12-23).
    static let smallSize: CGFloat = 12
    static var smallFont: NSFont { .systemFont(ofSize: smallSize) }
    /// Between the card's parts.
    static let gap: CGFloat = 4
    /// From the plate to the name.
    static let chipGap: CGFloat = 8
    /// A line per size, wrapped or not, in the same proportion to it (owner
    /// 2026-12-23), and the words in its middle.
    static let line: CGFloat = 18
    static let smallLine: CGFloat = 16
    /// The name's and the note's lines together: two read, and the third, if
    /// there is one, melts away (owner 2026-12-23).
    static let lines = 3
    static func shift(_ font: NSFont, _ line: CGFloat) -> CGFloat {
        ((line - (font.ascender - font.descender)) / 2 * 2).rounded() / 2
    }
    static var smallShift: CGFloat { shift(smallFont, smallLine) }
    /// The editor's box, smaller, and a bullet's dot.
    static let box: CGFloat = 12
    static let dot: CGFloat = 4
    /// From the signs' column to the words. The column is a box wide; every
    /// sign, a box, a dot or the foot's tick, stands on its middle, so the
    /// words of them all start at one edge (owner 2026-12-23).
    static let signGap: CGFloat = 5
    static let lead = bearing + box + signGap
    /// How deep the head melts: low and light, the bar above it is empty
    /// already (owner 2026-12-23).
    static let headMelt: CGFloat = 14

    /// The card's one way to set words.
    static func style(_ line: CGFloat) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }

    /// The name's words, or with `small` the note's and the foot's.
    static func words(_ text: String, _ color: NSColor, small: Bool = false) -> NSAttributedString {
        let font = small ? smallFont : font, line = small ? smallLine : line
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style(line),
            .baselineOffset: shift(font, line),
        ])
    }
    /// A label draws its words this far inside its frame: taken back, so they
    /// stand under the plate's edge.
    /// So is the blank before a letter: its stem stands there, not its box.
    static let textInset: CGFloat = 2 + bearing
    /// `Layout.letterBearing` at this size.
    static let bearing = Layout.letterBearing / 2
}

/// How many cards stand in a row of the page's room, and how wide.
enum CardGrid {
    static func fit(_ room: CGFloat) -> (count: Int, width: CGFloat) {
        let count = min(Card.columns, max(1, Int((room + Card.spacing) / (Card.minWidth + Card.spacing))))
        let width = ((room - CGFloat(count - 1) * Card.spacing) / CGFloat(count)).rounded(.down)
        return (count, min(width, Card.maxWidth))
    }
}

/// The archive: every task of every space as a card, as Notion's gallery
/// (owner 2026-12-22). A click opens the task, Esc goes back.
/// DESIGN-TODO: no mock in Sketch, the card follows the owner's picture.
@MainActor
final class LibraryView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let store: BoardStore
    private let collection = CardCollection()
    private let masonry = Masonry()
    private let ruler = CardView()
    private let scroll = SoftScrollView()
    private let empty = NSTextField(labelWithString: "")
    private(set) var entries: [NoteEntry] = []
    var onOpen: ((NoteEntry) -> Void)?
    /// A double click: the note in a window of its own (owner 2026-12-23).
    var onOpenWindow: ((NoteEntry) -> Void)?
    var onClose: (() -> Void)?
    /// A click waits this long for a second one: its pane, or the archive's
    /// window shutting, would come before the note's window. The system's own
    /// half a second made every click late.
    static var clickWait: TimeInterval { min(NSEvent.doubleClickInterval, 0.25) }
    private var click: DispatchWorkItem?

    init(store: BoardStore) {
        self.store = store
        super.init(frame: .zero)
        masonry.height = { [weak self] index, width in
            guard let self, entries.indices.contains(index) else { return 0 }
            return ruler.height(of: entries[index], width: width)
        }
        collection.collectionViewLayout = masonry
        collection.register(CardItem.self, forItemWithIdentifier: CardItem.id)
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.setAccessibilityLabel(L10n.Sidebar.archive)
        collection.onClose = { [weak self] in self?.onClose?() }
        collection.onReturn = { [weak self] in self?.open(self?.collection.selectionIndexPaths.first) }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = collection
        // The ends melt and the knob stops as in the board's columns: at the
        // bar above, over the window's footer below (owner 2026-12-22).
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = Layout.columnFooterHeight
        scroll.fadeTop = Card.headMelt
        scroll.growsTop = true
        filter.spaces = { [weak self] in self?.store.spaces.map { ($0.id, $0.name) } ?? [] }
        filter.onChange = { [weak self] in
            self?.reload()
            self?.rewind()
        }
        empty.textColor = .secondaryLabelColor
        for view in [scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    let filter = ArchiveFilterButton()
    /// The words of the palette's field; the page takes the board's.
    var query: String? {
        didSet {
            guard query != oldValue else { return }
            reload()
            rewind()
        }
    }

    func reload() {
        filter.keep(spaces: Set(store.spaces.map(\.id)))
        let words = query.flatMap { $0.isEmpty ? nil : $0 } ?? store.filterText
        let next = NotesIndex.matching(NotesIndex.all(store), words).filter(filter.filter.passes)
        empty.stringValue = words != nil || filter.filter.isOn ? L10n.Sidebar.archiveNothing : L10n.Sidebar.archiveEmpty
        empty.isHidden = !next.isEmpty
        guard next != entries else { return }
        entries = next
        collection.reloadData()
        masonry.invalidateLayout()
    }

    func focusList() { window?.makeFirstResponder(collection) }

    /// ↓ from the palette's field: the keys go to the cards, on the first.
    func enterList() {
        guard !entries.isEmpty else { return }
        focusList()
        if collection.selectionIndexPaths.isEmpty { collection.selectionIndexPaths = [IndexPath(item: 0, section: 0)] }
    }

    /// ↵ in the palette's field.
    func openFirst() { open(IndexPath(item: 0, section: 0)) }

    var list: NSView { collection }

    /// Between the page's side and its first card.
    static let margin = Card.inset

    /// As a page the cards run up to the window's top, under the head.
    var runsUnderBar = false { didSet { dressPage() } }

    /// The page's head, the board's own (owner 2026-12-23).
    private lazy var pageHead: HeadVeil = {
        let veil = HeadVeil(line: true)
        veil.translatesAutoresizingMaskIntoConstraints = false
        addSubview(veil)
        NSLayoutConstraint.activate([
            veil.topAnchor.constraint(equalTo: topAnchor),
            veil.leadingAnchor.constraint(equalTo: leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: trailingAnchor),
            veil.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
        ])
        follow(veil)
        return veil
    }()

    /// Bare at rest, there with the first points of the scroll.
    private func follow(_ veil: HeadVeil) {
        scroll.onScroll = { [weak veil] down in
            veil?.alphaValue = min(1, max(0, down / Layout.toolbarSpacing))
        }
    }

    /// Set aside for the system's bar only while that is compared with.
    private var systemHead: Bool { runsUnderBar && HeadTuning.archiveIsNative }

    private func dressPage() {
        let down = scroll.scrolledDown
        masonry.head = Card.underBar
        scroll.fadeTop = runsUnderBar ? 0 : Card.headMelt
        scroll.additionalSafeAreaInsets.bottom = systemHead ? Layout.columnFooterHeight : 0
        // Left to the system, it would lay its own edge under the bar as well.
        scroll.automaticallyAdjustsContentInsets = systemHead
        pageHead.isHidden = !runsUnderBar || systemHead
        if !systemHead { inset(runsUnderBar ? safeAreaInsets.top : 0, down: down) }
        needsLayout = true
    }

    private func inset(_ top: CGFloat, down: CGFloat) {
        scroll.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: Layout.columnFooterHeight, right: 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: down - top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func layout() {
        super.layout()
        guard runsUnderBar, !systemHead, scroll.contentInsets.top != safeAreaInsets.top else { return }
        inset(safeAreaInsets.top, down: scroll.scrolledDown)
    }

    /// The archive's name, on the page and in its window.
    static func title() -> NSTextField {
        let label = designLabel(
            L10n.Sidebar.archive, size: Typography.pageTitleSize,
            lineHeight: Typography.columnTitleLineHeight, weight: .semibold, color: Palette.textPrimary,
            dropsCellPadding: true
        )
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    /// The name in the bar's row of `host`.
    func placeTitle(_ title: NSTextField, in host: NSView) {
        host.addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin),
            title.topAnchor.constraint(
                equalTo: host.topAnchor,
                constant: (Layout.titlebarHeight - Typography.columnTitleLineHeight) / 2
                    - Typography.columnTitleInkLift
            ),
        ])
    }

    /// The filter at the end of the bar's row of `host`.
    func placeFilter(
        in host: NSView, trailing: NSLayoutXAxisAnchor,
        inset: CGFloat = Layout.toolbarSpacing, row: CGFloat = Layout.titlebarHeight
    ) {
        filter.view.removeFromSuperview()
        host.addSubview(filter.view)
        NSLayoutConstraint.activate([
            filter.view.topAnchor.constraint(
                equalTo: host.topAnchor, constant: (row - Layout.titlebarItemSize) / 2
            ),
            filter.view.trailingAnchor.constraint(equalTo: trailing, constant: -inset),
        ])
    }

    /// Another set of cards starts at its top.
    private func rewind() {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// In the palette's plate the field over the cards is their head.
    func wearPlate() {
        masonry.head = Card.spacing
        // No melt under the field: the cards just go under it (owner
        // 2026-12-23). The foot's stays.
        scroll.fadeTop = 0
        rewind()
    }

    /// In the plate the cards end at its foot, with no bar to clear.
    func fitFoot() {
        scroll.contentInsets.bottom = 0
        scroll.knobStop = CommandPalette.scrollStop
    }

    private func open(_ path: IndexPath?) {
        guard let path, entries.indices.contains(path.item) else { return }
        onOpen?(entries[path.item])
    }

    private func tap(_ entry: NoteEntry, clicks: Int) {
        click?.cancel()
        click = nil
        if clicks == 2 { onOpenWindow?(entry) }
        guard clicks == 1 else { return }
        let work = DispatchWorkItem { [weak self] in
            // Shut meanwhile, by Esc or its key: nothing to open.
            guard let self, window?.isVisible == true else { return }
            onOpen?(entry)
        }
        click = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.clickWait, execute: work)
    }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = view.makeItem(withIdentifier: CardItem.id, for: path)
        if let item = item as? CardItem {
            let entry = entries[path.item]
            let space = store.spaces.first { $0.id == entry.spaceId }
            item.card.show(entry, symbol: SpaceIcons.of(entry.spaceId), tint: SpacePalette.color(space?.color ?? 0))
            item.card.press = { [weak self] in self?.tap(entry, clicks: $0) }
        }
        return item
    }
}

private final class CardCollection: NSCollectionView {
    var onClose: (() -> Void)?
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onClose?()
        case 36, 49: onReturn?()
        default: super.keyDown(with: event)
        }
    }
}

/// Cards of their own heights, each into the shortest column, the columns
/// centred in the page.
private final class Masonry: NSCollectionViewLayout {
    var height: ((Int, CGFloat) -> CGFloat)?
    /// Over the first cards: in the plate as at its sides.
    var head = Card.inset { didSet { if head != oldValue { invalidateLayout() } } }
    private var frames: [NSRect] = []
    private var size = NSSize.zero

    private var room: CGFloat {
        collectionView?.enclosingScrollView?.contentSize.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        frames = []
        let outer = room
        size = NSSize(width: outer, height: 0)
        guard let collection = collectionView, collection.numberOfSections > 0 else { return }
        let inner = outer - 2 * Card.inset
        guard inner > 0 else { return }
        let (count, width) = CardGrid.fit(inner)
        let row = CGFloat(count) * (width + Card.spacing) - Card.spacing
        let left = ((outer - row) / 2).rounded()
        var tops = Array(repeating: head, count: count)
        for index in 0 ..< collection.numberOfItems(inSection: 0) {
            let column = tops.indices.min { tops[$0] < tops[$1] } ?? 0
            let tall = height?(index, width) ?? 0
            frames.append(NSRect(
                x: left + CGFloat(column) * (width + Card.spacing), y: tops[column], width: width, height: tall
            ))
            tops[column] += tall + Card.spacing
        }
        size.height = (tops.max() ?? 0) - Card.spacing + Card.inset
    }

    override var collectionViewContentSize: NSSize { size }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard frames.indices.contains(path.item) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        attributes.frame = frames[path.item]
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        frames.indices.filter { frames[$0].intersects(rect) }
            .compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool { bounds.width != size.width }
}

private final class CardItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    let card = CardView()

    override func loadView() { view = card }

    override var isSelected: Bool { didSet { card.chosen = isSelected } }

    override func prepareForReuse() {
        super.prepareForReuse()
        card.calm()
    }
}

private final class Surface: NSView {
    var fill = NSColor.controlBackgroundColor
    var line: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0

    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = fill.cgColor
        layer?.borderWidth = line == nil ? 0 : 1
        layer?.borderColor = line?.cgColor
    }
}

/// Cover, the space's sign, the title, the words under it, where it lives.
final class CardView: NSView {
    var press: ((_ clicks: Int) -> Void)?
    var chosen = false { didSet { plate.line = chosen ? .controlAccentColor : .separatorColor } }

    private let plate = Surface()
    private let cover = NSView()
    private let chip = BadgeView()
    /// The hover: the whole card a shade lighter or darker.
    private let shade = HoverFill(alpha: 0.05)
    private let hole = CAShapeLayer()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let words = NSTextField(wrappingLabelWithString: "")
    private let place = NSTextField(labelWithString: "")
    private let fade = CAGradientLayer()
    /// A name past its two lines melts at the last one, a place past the
    /// card's edge melts to the right: nothing ends in "…" (owner 2026-12-23).
    private let nameFade = CAGradientLayer()
    private let placeFade = CAGradientLayer()
    private var covered = false

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        chip.animatesIcon = false
        for layer in [fade, nameFade, placeFade] {
            layer.actions = [
                "position": NSNull(),
                "bounds": NSNull(),
                "startPoint": NSNull(),
                "endPoint": NSNull(),
                "locations": NSNull(),
            ]
        }
        plate.radius = Card.radius
        plate.line = .separatorColor
        cover.wantsLayer = true
        cover.layer?.contentsGravity = .resizeAspectFill
        cover.layer?.masksToBounds = true
        shade.radius = Card.radius
        // The cover is cut round the sign, so the card itself shows there.
        hole.fillRule = .evenOdd
        for label in [title, words] {
            label.isSelectable = false
            label.font = label === title ? Card.font : Card.smallFont
            label.cell?.truncatesLastVisibleLine = false
        }
        words.textColor = Palette.textSecondary
        place.textColor = .tertiaryLabelColor
        place.font = Card.smallFont
        place.lineBreakMode = .byClipping
        place.wantsLayer = true
        title.wantsLayer = true
        placeFade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        placeFade.startPoint = CGPoint(x: 0, y: 0.5)
        placeFade.endPoint = CGPoint(x: 1, y: 0.5)
        // The words melt away at their foot, as in the owner's picture.
        words.wantsLayer = true
        // Smeared over the whole note and eased at both ends: no line shows
        // where the melt begins or where it is over (owner 2026-12-22).
        fade.colors = (0...16).map { step in
            let at = CGFloat(step) / 16
            return NSColor.black.withAlphaComponent(1 - at * at * (3 - 2 * at)).cgColor
        }
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        nameFade.colors = fade.colors
        nameFade.endPoint = fade.endPoint
        words.layer?.mask = fade
        addSubview(plate)
        for view in [shade, cover, chip, title, words, place] { plate.addSubview(view) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ entry: NoteEntry, symbol: String, tint: NSColor?) {
        fill(entry)
        cover.layer?.contents = entry.cover.flatMap(TaskImages.thumbnail)
        chip.icon = symbol
        chip.tint = tint
        setAccessibilityLabel("\(entry.title), \(entry.place)\(entry.done ? ", " + L10n.Common.done : "")")
        needsLayout = true
    }

    /// The card's words, which alone decide its height.
    private func fill(_ entry: NoteEntry) {
        covered = entry.cover != nil
        cover.isHidden = !covered
        title.attributedStringValue = Card.words(entry.title, .labelColor)
        title.maximumNumberOfLines = 2
        words.attributedStringValue = Self.preview(entry.snippet)
        words.isHidden = entry.snippet.isEmpty
        place.attributedStringValue = Self.foot(entry)
    }

    /// The note as the app draws it, only to look at: our boxes and bullets
    /// for the markdown's, at the properties' size in the quieter ink
    /// (owner 2026-12-22).
    static func preview(_ snippet: String) -> NSAttributedString {
        let size = Card.smallSize
        let font = Card.smallFont
        let result = NSMutableAttributedString()
        for line in snippet.components(separatedBy: "\n") {
            var text = line
            var face = font
            var mark: NSAttributedString?
            if let item = NotesIndex.checkItem(line) {
                mark = box(checked: item.done, font: font)
                text = String(item.text)
            } else if line.hasPrefix("- ") {
                mark = dot(font: font)
                text = String(line.dropFirst(2))
            } else if line.hasPrefix("## ") {
                face = .systemFont(ofSize: size, weight: .semibold)
                text = String(line.dropFirst(3))
            } else if line.hasPrefix("|") {
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The rule under a table's head says nothing.
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                text = cells.filter { !$0.isEmpty }.joined(separator: " · ")
            } else if line == "---" {
                continue
            }
            let words = NSMutableAttributedString(attributedString: PageMarks.shown(text, attributes: [:]))
            words.enumerateAttribute(
                .attachment, in: NSRange(location: 0, length: words.length), options: .reverse
            ) { value, range, _ in
                if let chip = value as? PageLinks.Attachment {
                    words.replaceCharacters(in: range, with: PageLinks.short(chip.name ?? chip.source))
                }
            }
            for link in PageLinks.find(in: words.string).reversed()
            where words.attribute(PageMarks.key, at: link.range.location, effectiveRange: nil) == nil {
                words.replaceCharacters(in: link.range, with: PageLinks.short(PageLinks.label(link.url, title: nil)))
            }
            text = words.string
            let paragraph = Card.style(Card.smallLine)
            let row = NSMutableAttributedString()
            if let mark {
                row.append(mark)
                paragraph.headIndent = Card.lead
                // As the editor wraps; only a single long word is cut, wrapped
                // whole it left its box alone.
                if !text.contains(" ") { paragraph.lineBreakMode = .byCharWrapping }
            }
            row.append(words)
            if result.length > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
            row.addAttributes(
                [
                    .font: face, .foregroundColor: Palette.textSecondary, .paragraphStyle: paragraph,
                    .baselineOffset: Card.smallShift,
                ],
                range: NSRange(location: 0, length: row.length)
            )
            result.append(row)
        }
        PageMarks.dress(result)
        return result
    }

    /// Where the task lives, and before it the tick of one that is done
    /// (owner 2026-12-22: the title is the name alone, the tick a bare mark).
    static func foot(_ entry: NoteEntry) -> NSAttributedString {
        let row = NSMutableAttributedString(attributedString: Card.words(entry.place, .tertiaryLabelColor, small: true))
        if entry.done {
            row.insert(tick(font: Card.smallFont), at: 0)
            row.addAttribute(.baselineOffset, value: Card.smallShift, range: NSRange(location: 0, length: 1))
        }
        let paragraph = Card.style(Card.smallLine)
        paragraph.lineBreakMode = .byClipping
        row.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: row.length))
        return row
    }

    private static func dot(font: NSFont) -> NSAttributedString {
        sign(NSSize(width: Card.dot, height: Card.dot), middle: font.xHeight) {
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: Card.dot, height: Card.dot)).fill()
        }
    }

    /// The foot's bare tick, placed by its ink: the glyph's own blanks set it
    /// off the signs above.
    private static func tick(font: NSFont) -> NSAttributedString {
        func line() -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: "✓", attributes: [
                .font: Card.font, .foregroundColor: NSColor.tertiaryLabelColor,
            ]))
        }
        let ink = CTLineGetBoundsWithOptions(line(), .useGlyphPathBounds)
        return sign(ink.size, middle: font.capHeight) {
            MainActor.assumeIsolated {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                context.textPosition = CGPoint(x: -ink.minX, y: -ink.minY)
                CTLineDraw(line(), context)
            }
        }
    }

    /// A line's sign, on the middle of the signs' column and at the `middle`
    /// of its words: a box by the capitals, a dot by the small letters. The
    /// gap to the words is the sign's own: a tab turns into a space in a line
    /// cut with "…", 2 pt short.
    private static func sign(
        _ size: NSSize, middle: CGFloat, _ draw: @escaping @Sendable () -> Void
    ) -> NSAttributedString {
        let image = NSImage(size: NSSize(width: Card.lead, height: size.height), flipped: false) { _ in
            let shift = NSAffineTransform()
            shift.translateX(by: Card.bearing + (Card.box - size.width) / 2, yBy: 0)
            shift.concat()
            draw()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(
            x: 0, y: (middle - size.height).rounded() / 2, width: Card.lead, height: size.height
        )
        return NSAttributedString(attachment: attachment)
    }

    /// The board's own box, shrunk with the words.
    private static func box(checked: Bool, font: NSFont) -> NSAttributedString {
        let side = Card.box
        return sign(NSSize(width: side, height: side), middle: font.capHeight) {
            MainActor.assumeIsolated {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                context.scaleBy(x: side / Layout.checkboxSize, y: side / Layout.checkboxSize)
                CheckboxView.drawSquare(
                    in: CGRect(x: 0, y: 0, width: Layout.checkboxSize, height: Layout.checkboxSize),
                    state: checked ? .checked : .unchecked, flipped: false,
                    appearance: NSAppearance.currentDrawing(), in: context
                )
            }
        }
    }

    /// What decides a card's height. Measuring one lays out three labels, so
    /// every card is measured once: not at each key of a search, nor at each
    /// step of a window's resize.
    private struct Shape: Hashable {
        let title: String, snippet: String, place: String
        let done: Bool, covered: Bool
        let width: CGFloat
    }
    private static var heights: [Shape: CGFloat] = [:]

    func height(of entry: NoteEntry, width: CGFloat) -> CGFloat {
        let shape = Shape(
            title: entry.title, snippet: entry.snippet, place: entry.place,
            done: entry.done, covered: entry.cover != nil, width: width
        )
        if let known = Self.heights[shape] { return known }
        fill(entry)
        let tall = arrange(width: width)
        // Narrow windows pass through many widths: start over, never grow.
        if Self.heights.count > 30_000 { Self.heights.removeAll() }
        Self.heights[shape] = tall
        return tall
    }

    func calm() { shade.show(false, fading: false) }

    override func mouseEntered(with event: NSEvent) { shade.show(true) }

    override func mouseExited(with event: NSEvent) { shade.show(false) }

    override func layout() {
        super.layout()
        plate.frame = bounds
        shade.frame = bounds
        _ = arrange(width: bounds.width)
    }

    /// Lays the parts from the top and says how tall the card came out.
    private func arrange(width: CGFloat) -> CGFloat {
        let inner = width - 2 * Card.padding
        let left = Card.padding - Card.textInset
        let wide = inner + 2 * Card.textInset
        func height(_ label: NSTextField) -> CGFloat {
            label.sizeThatFits(NSSize(width: wide, height: 400)).height
        }
        cover.frame = NSRect(x: 0, y: 0, width: width, height: Card.cover)
        // Half on the cover, half under it.
        let chipTop = covered ? Card.cover - Card.chip / 2 : Card.padding
        chip.frame = NSRect(x: Card.padding, y: chipTop, width: Card.chip, height: Card.chip)
        cut()
        title.frame = NSRect(x: left, y: chip.frame.maxY + Card.chipGap, width: wide, height: height(title))
        var end = title.frame.maxY
        title.maximumNumberOfLines = 0
        let long = height(title) > title.frame.height + 1
        title.maximumNumberOfLines = 2
        nameFade.frame = title.bounds
        nameFade.startPoint = CGPoint(x: 0.5, y: max(0, 1 - Card.line / max(title.frame.height, 1)))
        title.layer?.mask = long ? nameFade : nil
        var melted = false
        if !words.isHidden {
            let named = Int((title.frame.height / Card.line).rounded())
            words.maximumNumberOfLines = max(1, Card.lines - named)
            words.frame = NSRect(x: left, y: end + Card.gap, width: wide, height: height(words))
            end = words.frame.maxY
            let shown = Int((words.frame.height / Card.smallLine).rounded())
            melted = named + shown >= Card.lines
            fade.frame = words.bounds
            // Only the last line goes: what is over it is whole.
            fade.startPoint = CGPoint(x: 0.5, y: max(0, 1 - Card.smallLine / max(words.frame.height, 1)))
        }
        // Right under a bare name, its second line (owner 2026-12-22).
        words.layer?.mask = melted ? fade : nil
        // A melted line is a faint spot: the foot comes up to the ink.
        let foot = words.isHidden || melted ? end : end + Card.gap
        place.frame = NSRect(x: left, y: foot, width: wide, height: height(place))
        placeFade.frame = place.bounds
        placeFade.locations = [0, NSNumber(value: Double(max(0, 1 - 24 / max(wide, 1)))), 1]
        place.layer?.mask = place.attributedStringValue.size().width > inner ? placeFade : nil
        return (place.frame.maxY + Card.footPadding).rounded(.up)
    }

    /// The sign's cut: the cover's rect less the sign's own shape, grown by
    /// the ring. The cover counts from its foot, where the sign's middle is.
    private func cut() {
        let gap = NSRect(
            x: Card.padding - Card.ring, y: -Card.chip / 2 - Card.ring,
            width: Card.chip + 2 * Card.ring, height: Card.chip + 2 * Card.ring
        )
        let path = CGMutablePath()
        path.addRect(cover.bounds)
        path.addPath(NSBezierPath.smooth(gap, radius: BadgeView.radius(height: Card.chip) + Card.ring).cgPath)
        hole.path = path
        hole.frame = cover.bounds
        cover.layer?.mask = hole
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press?(event.clickCount) }
    }
}

/// The archive over the window: it stands in ⌘P's plate, in place of the
/// commands (owner 2026-12-23). A click outside shuts it, Esc goes back.
@MainActor
final class ArchiveWindow {
    let library: LibraryView
    var onClose: (() -> Void)?
    let palette: CommandPalette
    private var shown = false

    init(store: BoardStore, palette: CommandPalette) {
        library = LibraryView(store: store)
        self.palette = palette
    }

    func present(over window: NSWindow) {
        shown = true
        palette.showArchive(library, over: window) { [weak self] in self?.ended() }
    }

    func close() {
        guard shown else { return }
        palette.close()
    }

    /// Left, shut or put aside: the plate says so once.
    private func ended() {
        guard shown else { return }
        shown = false
        onClose?()
    }
}

import AppKit
import YattFFIBindings
import YattUI

private enum Card {
    static let minWidth: CGFloat = 240
    /// Three at the most, in a page no wider than this: more was a wall
    /// (owner 2026-12-22).
    static let columns = 3
    static let page: CGFloat = 840
    static let spacing: CGFloat = 16
    static let inset: CGFloat = 24
    static let radius: CGFloat = 16
    static let padding: CGFloat = 16
    static let cover: CGFloat = 96
    /// The space's plate, as big as a page's checkbox (owner 2026-12-22).
    static let chip = Layout.titleCheckboxSize
    /// The cut the sign makes in the cover, round itself.
    static let ring: CGFloat = 3
    /// One size for the whole card, the properties' (owner 2026-12-22).
    static var font: NSFont { .systemFont(ofSize: Typography.propSize) }
    /// Between the card's parts.
    static let gap: CGFloat = 4
    /// The note's lines are the editor's own, scaled with the words (owner
    /// 2026-12-22): its line, the air under it, its box and its step.
    static var scale: CGFloat { Typography.propSize / Typography.taskSize }
    static var line: CGFloat { (Typography.taskLineHeight * scale).rounded() }
    static var spacing8: CGFloat { (8 * scale).rounded() }
    static var box: CGFloat { (Layout.checkboxSize * scale).rounded() }
    static var mark: CGFloat { (Layout.paneTextStep * scale).rounded() }
    /// A label draws its words this far inside its frame: taken back, so they
    /// stand under the plate's edge.
    static let textInset: CGFloat = 2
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
    private let scroll = PaletteScroll()
    private let empty = NSTextField(labelWithString: "")
    private(set) var entries: [NoteEntry] = []
    var onOpen: ((NoteEntry) -> Void)?
    var onClose: (() -> Void)?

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
        // The window's footer (search, timer) floats over the page's end.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = 64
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

    /// The page runs under the window's bar, and the system melts the cards
    /// there as everywhere under a toolbar (owner 2026-12-22).
    override func layout() {
        let top = safeAreaInsets.top
        if scroll.contentInsets.top != top {
            let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 0.5
            scroll.contentInsets.top = top
            if atTop {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: -top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        super.layout()
    }

    func reload() {
        let next = NotesIndex.matching(NotesIndex.all(store), store.filterText)
        empty.stringValue = store.filterText != nil ? L10n.Sidebar.archiveNothing : L10n.Sidebar.archiveEmpty
        empty.isHidden = !next.isEmpty
        guard next != entries else { return }
        entries = next
        collection.reloadData()
        masonry.invalidateLayout()
    }

    func focusList() { window?.makeFirstResponder(collection) }

    var list: NSView { collection }

    /// In the plate the cards end at its foot, with no bar to clear.
    func fitFoot() { scroll.contentInsets.bottom = 0 }

    private func open(_ path: IndexPath?) {
        guard let path, entries.indices.contains(path.item) else { return }
        onOpen?(entries[path.item])
    }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = view.makeItem(withIdentifier: CardItem.id, for: path)
        if let item = item as? CardItem {
            let entry = entries[path.item]
            let space = store.spaces.first { $0.id == entry.spaceId }
            item.card.show(entry, symbol: SpaceIcons.of(entry.spaceId), tint: SpacePalette.color(space?.color ?? 0))
            item.card.press = { [weak self] in self?.onOpen?(entry) }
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
        let inner = min(Card.page, outer - 2 * Card.inset)
        guard inner > 0 else { return }
        let fit = Int((inner + Card.spacing) / (Card.minWidth + Card.spacing))
        let count = max(1, min(Card.columns, fit))
        let width = ((inner - CGFloat(count - 1) * Card.spacing) / CGFloat(count)).rounded(.down)
        let left = ((outer - inner) / 2).rounded()
        var tops = Array(repeating: Card.inset, count: count)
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
    var press: (() -> Void)?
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
    private var covered = false

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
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
            label.font = Card.font
            label.cell?.truncatesLastVisibleLine = true
        }
        words.textColor = Palette.textSecondary
        place.textColor = .tertiaryLabelColor
        place.font = Card.font
        place.lineBreakMode = .byTruncatingTail
        // The words melt away at their foot, as in the owner's picture.
        words.wantsLayer = true
        fade.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.startPoint = CGPoint(x: 0.5, y: 0.25)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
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
        title.stringValue = entry.title
        title.maximumNumberOfLines = 3
        words.attributedStringValue = Self.preview(entry.snippet)
        words.maximumNumberOfLines = 4
        words.isHidden = entry.snippet.isEmpty
        place.attributedStringValue = Self.foot(entry)
    }

    /// The note as the app draws it, only to look at: our boxes and bullets
    /// for the markdown's, at the properties' size in the quieter ink
    /// (owner 2026-12-22).
    static func preview(_ snippet: String) -> NSAttributedString {
        let size = Typography.propSize
        let font = NSFont.systemFont(ofSize: size)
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
            for link in PageLinks.find(in: text).reversed() {
                text = (text as NSString).replacingCharacters(in: link.range, with: PageLinks.label(link.url, title: nil))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.minimumLineHeight = Card.line
            paragraph.maximumLineHeight = Card.line
            paragraph.paragraphSpacing = Card.spacing8
            let row = NSMutableAttributedString()
            if let mark {
                row.append(mark)
                row.append(NSAttributedString(string: "\t"))
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: Card.mark)]
                paragraph.headIndent = Card.mark
                // As the editor wraps; only a single long word is cut, wrapped
                // whole it left its box alone.
                if !text.contains(" ") { paragraph.lineBreakMode = .byTruncatingTail }
            }
            row.append(NSAttributedString(string: text))
            if result.length > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
            row.addAttributes(
                [.font: face, .foregroundColor: Palette.textSecondary, .paragraphStyle: paragraph],
                range: NSRange(location: 0, length: row.length)
            )
            result.append(row)
        }
        return result
    }

    /// Where the task lives, and before it the tick of one that is done
    /// (owner 2026-12-22: the title is the name alone, the tick a bare mark).
    static func foot(_ entry: NoteEntry) -> NSAttributedString {
        let font = Card.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let row = NSMutableAttributedString()
        row.append(NSAttributedString(string: (entry.done ? "✓ " : "") + entry.place))
        row.addAttributes(
            [.font: font, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: row.length)
        )
        return row
    }

    /// The editor's bullet: its dot on the boxes' own axis.
    private static func dot(font: NSFont) -> NSAttributedString {
        let side = Card.box
        let round = (4 * Card.scale * 2).rounded() / 2
        return sign(font: font) {
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: (side - round) / 2, y: (side - round) / 2, width: round, height: round)).fill()
        }
    }

    /// A sign the size of a box, standing on the middle of its line.
    private static func sign(font: NSFont, _ draw: @escaping @Sendable () -> Void) -> NSAttributedString {
        let side = Card.box
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            draw()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }

    /// The board's own box, shrunk with the words.
    private static func box(checked: Bool, font: NSFont) -> NSAttributedString {
        let side = Card.box
        return sign(font: font) {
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

    func height(of entry: NoteEntry, width: CGFloat) -> CGFloat {
        fill(entry)
        return arrange(width: width)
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
        title.frame = NSRect(x: left, y: chip.frame.maxY + Card.gap, width: wide, height: height(title))
        var end = title.frame.maxY
        if !words.isHidden {
            words.frame = NSRect(x: left, y: end + Card.gap, width: wide, height: height(words))
            end = words.frame.maxY
            let whole = words.attributedStringValue.boundingRect(
                with: NSSize(width: inner - 4, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin
            ).height
            words.layer?.mask = whole > words.frame.height + 1 ? fade : nil
            fade.frame = words.bounds
        }
        place.frame = NSRect(x: left, y: end + Card.gap, width: wide, height: height(place))
        return (place.frame.maxY + Card.padding).rounded(.up)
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
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press?() }
    }
}

/// The archive over the window, in the palette's own window (owner
/// 2026-12-22). A click outside or Esc shuts it.
@MainActor
final class ArchiveWindow {
    let library: LibraryView
    var onClose: (() -> Void)?
    private let shell = PaletteWindow(size: NSSize(width: CommandPalette.archiveWidth, height: CommandPalette.maxHeight))

    init(store: BoardStore) {
        library = LibraryView(store: store)
        library.frame = shell.root.bounds
        library.autoresizingMask = [.width, .height]
        shell.root.addSubview(library)
        library.onClose = { [weak self] in self?.close() }
        shell.onOutside = { [weak self] in self?.close() }
        shell.onResign = { [weak self] in self?.close(keyBack: false) }
    }

    private var shown = false

    func present(over window: NSWindow) {
        library.reload()
        shown = true
        shell.present(over: window, focus: library.list)
        library.fitFoot()
    }

    func close(keyBack: Bool = true) {
        guard shown else { return }
        shown = false
        shell.dismiss(keyBack: keyBack)
        onClose?()
    }
}

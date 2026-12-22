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
    static let chip: CGFloat = 32
    /// The cut the sign makes in the cover, round itself.
    static let ring: CGFloat = 3
    static let chipRadius: CGFloat = 9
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
    private let scroll = NSScrollView()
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
            item.card.show(entry, symbol: SpaceIcons.of(entry.spaceId), tint: SpacePalette.tint(space?.color ?? 0))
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
private final class CardView: NSView {
    var press: (() -> Void)?
    var chosen = false { didSet { plate.line = chosen ? .controlAccentColor : .separatorColor } }

    private let plate = Surface()
    private let cover = NSView()
    private let chip = Surface()
    private let sign = NSImageView()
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
        chip.radius = Card.chipRadius
        chip.fill = .clear
        chip.line = .separatorColor
        hole.fillRule = .evenOdd
        for label in [title, words] {
            label.isSelectable = false
            label.font = .systemFont(ofSize: 15)
            label.cell?.truncatesLastVisibleLine = true
        }
        words.textColor = .secondaryLabelColor
        place.textColor = .tertiaryLabelColor
        place.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        place.lineBreakMode = .byTruncatingTail
        // The words melt away at their foot, as in the owner's picture.
        words.wantsLayer = true
        fade.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0.25).cgColor]
        fade.startPoint = CGPoint(x: 0.5, y: 0.5)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        words.layer?.mask = fade
        chip.addSubview(sign)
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

    func show(_ entry: NoteEntry, symbol: String, tint: NSColor) {
        fill(entry)
        cover.layer?.contents = entry.cover.flatMap(TaskImages.thumbnail)
        sign.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        sign.contentTintColor = tint
        setAccessibilityLabel("\(entry.title), \(entry.place)")
        needsLayout = true
    }

    /// The card's words, which alone decide its height.
    private func fill(_ entry: NoteEntry) {
        covered = entry.cover != nil
        cover.isHidden = !covered
        title.stringValue = entry.done ? "✓ \(entry.title)" : entry.title
        title.maximumNumberOfLines = 3
        words.stringValue = entry.snippet
        words.maximumNumberOfLines = 4
        words.isHidden = entry.snippet.isEmpty
        place.stringValue = entry.place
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
        func height(_ label: NSTextField) -> CGFloat {
            label.sizeThatFits(NSSize(width: inner, height: 400)).height
        }
        cover.frame = NSRect(x: 0, y: 0, width: width, height: Card.cover)
        // Half on the cover, half under it.
        let chipTop = covered ? Card.cover - Card.chip / 2 : Card.padding
        chip.frame = NSRect(x: Card.padding, y: chipTop, width: Card.chip, height: Card.chip)
        sign.frame = chip.bounds.insetBy(dx: 7, dy: 7)
        cut()
        title.frame = NSRect(x: Card.padding, y: chip.frame.maxY + 10, width: inner, height: height(title))
        var end = title.frame.maxY
        if !words.isHidden {
            words.frame = NSRect(x: Card.padding, y: end + 6, width: inner, height: height(words))
            end = words.frame.maxY
            let whole = words.attributedStringValue.boundingRect(
                with: NSSize(width: inner - 4, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin
            ).height
            words.layer?.mask = whole > words.frame.height + 1 ? fade : nil
            fade.frame = words.bounds
        }
        place.frame = NSRect(x: Card.padding, y: end + 12, width: inner, height: 14)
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
        path.addPath(NSBezierPath.smooth(gap, radius: Card.chipRadius + Card.ring).cgPath)
        hole.path = path
        hole.frame = cover.bounds
        cover.layer?.mask = hole
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press?() }
    }
}

/// The archive over the board when the spaces stand in the bar: the window
/// dims, a plate holds the cards. A click outside or Esc shuts it.
@MainActor
final class ArchivePopup: NSView {
    let library: LibraryView
    var onClose: (() -> Void)?
    private let plate = Surface()

    init(store: BoardStore) {
        library = LibraryView(store: store)
        super.init(frame: .zero)
        plate.radius = 24
        plate.fill = .windowBackgroundColor
        plate.line = .separatorColor
        library.onClose = { [weak self] in self?.onClose?() }
        addSubview(plate)
        plate.addSubview(library)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(in head: NSView) {
        frame = head.bounds
        autoresizingMask = [.width, .height]
        head.addSubview(self, positioned: .above, relativeTo: nil)
        layoutSubtreeIfNeeded()
        library.reload()
        library.focusList()
        alphaValue = 0
        Glide.alpha(self, to: 1, law: Motion.faster.eased)
    }

    override func layout() {
        super.layout()
        let size = NSSize(width: min(840, bounds.width - 80), height: min(620, bounds.height - 80))
        plate.frame = NSRect(
            x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
            width: size.width, height: size.height
        )
        library.frame = plate.bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.18).setFill()
        bounds.fill(using: .sourceOver)
    }

    override func mouseDown(with event: NSEvent) {
        if !plate.frame.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

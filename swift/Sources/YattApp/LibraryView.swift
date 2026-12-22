import AppKit
import YattFFIBindings
import YattUI

private enum Card {
    static let minWidth: CGFloat = 240
    static let height: CGFloat = 232
    static let spacing: CGFloat = 12
    static let inset: CGFloat = 24
    static let radius: CGFloat = 16
    static let padding: CGFloat = 16
    static let cover: CGFloat = 96
    static let chip: CGFloat = 32
}

/// The archive: every task of every space as a card, as Notion's gallery
/// (owner 2026-12-22). A click opens the task, Esc goes back.
/// DESIGN-TODO: no mock in Sketch, the card follows the owner's picture.
@MainActor
final class LibraryView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let store: BoardStore
    private let collection = CardCollection()
    private let layoutGrid = NSCollectionViewFlowLayout()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private(set) var entries: [NoteEntry] = []
    var onOpen: ((NoteEntry) -> Void)?
    var onClose: (() -> Void)?

    init(store: BoardStore) {
        self.store = store
        super.init(frame: .zero)
        layoutGrid.minimumInteritemSpacing = Card.spacing
        layoutGrid.minimumLineSpacing = Card.spacing
        layoutGrid.sectionInset = NSEdgeInsets(top: Card.inset, left: Card.inset, bottom: Card.inset, right: Card.inset)
        collection.collectionViewLayout = layoutGrid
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

    /// As many equal cards in a row as fit.
    override func layout() {
        super.layout()
        let room = scroll.contentSize.width - 2 * Card.inset
        guard room > 0 else { return }
        let count = max(1, ((room + Card.spacing) / (Card.minWidth + Card.spacing)).rounded(.down))
        let width = ((room - (count - 1) * Card.spacing) / count).rounded(.down)
        let size = NSSize(width: width, height: Card.height)
        if layoutGrid.itemSize != size {
            layoutGrid.itemSize = size
            layoutGrid.invalidateLayout()
        }
    }

    func reload() {
        let next = NotesIndex.matching(NotesIndex.all(store), store.filterText)
        empty.stringValue = store.filterText != nil ? L10n.Sidebar.archiveNothing : L10n.Sidebar.archiveEmpty
        empty.isHidden = !next.isEmpty
        guard next != entries else { return }
        entries = next
        collection.reloadData()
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

private final class CardItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    let card = CardView()

    override func loadView() { view = card }

    override var isSelected: Bool { didSet { card.chosen = isSelected } }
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
        chip.radius = 9
        chip.fill = .windowBackgroundColor
        chip.line = .separatorColor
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
        for view in [cover, chip, title, words, place] { plate.addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ entry: NoteEntry, symbol: String, tint: NSColor) {
        let image = entry.cover.flatMap(TaskImages.thumbnail)
        covered = image != nil
        cover.layer?.contents = image
        cover.isHidden = !covered
        sign.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        sign.contentTintColor = tint
        title.stringValue = entry.done ? "✓ \(entry.title)" : entry.title
        title.maximumNumberOfLines = covered ? 2 : 4
        words.stringValue = entry.snippet
        words.maximumNumberOfLines = covered ? 2 : 3
        words.isHidden = entry.snippet.isEmpty
        place.stringValue = entry.place
        setAccessibilityLabel("\(entry.title), \(entry.place)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        plate.frame = bounds
        let width = bounds.width - 2 * Card.padding
        cover.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Card.cover)
        let chipTop = covered ? Card.cover - Card.chip * 0.75 : Card.padding
        chip.frame = NSRect(x: Card.padding, y: chipTop, width: Card.chip, height: Card.chip)
        sign.frame = chip.bounds.insetBy(dx: 7, dy: 7)
        place.frame = NSRect(x: Card.padding, y: bounds.height - Card.padding - 14, width: width, height: 14)
        func height(_ label: NSTextField) -> CGFloat {
            label.sizeThatFits(NSSize(width: width, height: 400)).height
        }
        title.frame = NSRect(x: Card.padding, y: chip.frame.maxY + 10, width: width, height: height(title))
        let top = title.frame.maxY + 6
        let room = place.frame.minY - 6 - top
        words.frame = NSRect(x: Card.padding, y: top, width: width, height: max(0, min(height(words), room)))
        fade.frame = words.bounds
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

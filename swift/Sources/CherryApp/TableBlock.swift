import AppKit
import CherryUI

/// A block the page text only holds a place for (picture, video, table).
class HeldBlock: NSTextAttachment {
    var blockId = ""
}

/// A table as the markdown the page stores.
enum TableMarkdown {
    static let empty = "|  |  |\n| --- | --- |\n|  |  |"

    static func cells(_ markdown: String) -> [[String]] {
        var rows = markdown.components(separatedBy: "\n").map { line -> [String] in
            var cells: [String] = []
            var cell = ""
            var escaped = false
            for character in line.dropFirst() {
                if escaped {
                    if character != "|" { cell.append("\\") }
                    cell.append(character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "|" {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                } else {
                    cell.append(character)
                }
            }
            if escaped { cell.append("\\") }
            if !cell.trimmingCharacters(in: .whitespaces).isEmpty {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
            }
            return cells
        }
        if rows.count > 1 { rows.remove(at: 1) }
        rows = rows.map { $0.map { $0.replacingOccurrences(of: "<br>", with: "\n") } }
        let width = max(1, rows.map(\.count).max() ?? 1)
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    /// Column widths live in the dashes of the separator, in percent; equal
    /// columns are written `---`.
    static func widths(_ markdown: String) -> [CGFloat]? {
        let lines = markdown.components(separatedBy: "\n")
        guard lines.count > 1 else { return nil }
        let dashes = lines[1].split(separator: "|").map { $0.filter { $0 == "-" }.count }
        let sum = dashes.reduce(0, +)
        guard dashes.count > 1, dashes.allSatisfy({ $0 >= 5 }), (98...102).contains(sum) else { return nil }
        return dashes.map { CGFloat($0) / CGFloat(sum) }
    }

    static func text(_ rows: [[String]], widths: [CGFloat]? = nil) -> String {
        var lines = rows.map { row in
            "| " + row.map {
                $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
            }.joined(separator: " | ") + " |"
        }
        let count = rows.first?.count ?? 1
        let dashes = widths?.count == count ? widths!.map { max(5, Int(($0 * 100).rounded())) } : nil
        lines.insert(
            "|" + (0..<count).map { " " + String(repeating: "-", count: dashes?[$0] ?? 3) + " |" }.joined(),
            at: 1
        )
        return lines.joined(separator: "\n")
    }
}

/// Sizes shared by the room in the text and the grid over it.
enum TableMetrics {
    static let rowHeight: CGFloat = 40
    static let inset: CGFloat = 6
    static let radius: CGFloat = 8

    static func attributes(header: Bool, right: Bool) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Typography.taskLineHeight
        paragraph.maximumLineHeight = Typography.taskLineHeight
        paragraph.alignment = right ? .right : .left
        return [
            .font: NSFont.systemFont(ofSize: Typography.taskSize),
            .foregroundColor: header ? NSColor.tertiaryLabelColor : Palette.textPrimary,
            .paragraphStyle: paragraph,
        ]
    }

    /// Room around the grid for the handles and the «+» bars, kept always so
    /// nothing moves under the pointer.
    static let top: CGFloat = 10
    static let bottom: CGFloat = 18
    static let trail: CGFloat = 18
    /// The first column leaves room for the row handle.
    static let lead: CGFloat = 10

    static func columns(_ count: Int, width: CGFloat, widths: [CGFloat]?) -> [CGFloat] {
        let grid = max(1, width - trail)
        let count = max(1, count)
        guard let widths, widths.count == count else {
            return Array(repeating: grid / CGFloat(count), count: count)
        }
        return widths.map { $0 * grid }
    }

    static func textInset(_ column: Int) -> CGFloat { column == 0 ? lead : inset }

    /// A row is as tall as its longest wrapped cell.
    static func heights(_ cells: [[String]], width: CGFloat, widths: [CGFloat]? = nil) -> [CGFloat] {
        let columns = columns(cells.first?.count ?? 1, width: width, widths: widths)
        let font = NSFont.systemFont(ofSize: Typography.taskSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Typography.taskLineHeight
        paragraph.maximumLineHeight = Typography.taskLineHeight
        return cells.map { row in
            row.enumerated().map { c, value in
                // As drawn, without the signs of the marks.
                // Main thread only, as the note's layout is.
                nonisolated(unsafe) var drawn = NSAttributedString()
                nonisolated(unsafe) let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
                MainActor.assumeIsolated {
                    // An empty last line still takes its height.
                    let shown = NSMutableAttributedString(attributedString: PageMarks.shownLines(
                        value.hasSuffix("\n") ? value + " " : value, attributes: base
                    ))
                    PageMarks.dress(shown)
                    drawn = shown
                }
                let text = drawn.boundingRect(
                    with: NSSize(
                        width: max(1, columns[min(c, columns.count - 1)] - textInset(c) - inset),
                        height: .greatestFiniteMagnitude
                    ),
                    options: .usesLineFragmentOrigin
                )
                return max(rowHeight, ceil(text.height) + rowHeight - Typography.taskLineHeight)
            }.max() ?? rowHeight
        }
    }

    /// A column of nothing but numbers under its header reads from the right.
    static func isNumeric(_ cells: [[String]], column: Int) -> Bool {
        let values = cells.dropFirst().map { $0[column] }.filter { !$0.isEmpty }
        return !values.isEmpty && values.allSatisfy {
            $0.range(of: "^[-+−]?[$€₽]? ?[0-9][0-9 .,\u{a0}]*( ?(%|₽|\\$|€))?$", options: .regularExpression) != nil
        }
    }
}

/// Reserves the room of a table; `TableView` lies over it.
final class TableAttachment: HeldBlock {
    /// Main thread only, like a picture's width.
    nonisolated(unsafe) var cells: [[String]] = []
    nonisolated(unsafe) var widths: [CGFloat]?
    var markdown: String

    @MainActor
    init(blockId: String, markdown: String) {
        self.markdown = markdown
        super.init(data: nil, ofType: nil)
        self.blockId = blockId
        cells = TableMarkdown.cells(markdown)
        widths = TableMarkdown.widths(markdown)
        image = NSImage(size: NSSize(width: 1, height: 1))
        allowsTextAttachmentView = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    nonisolated func size(forWidth available: CGFloat) -> CGSize {
        let width = floor(available)
        let rows = TableMetrics.heights(cells, width: width, widths: widths).reduce(0, +)
        return CGSize(width: width, height: TableMetrics.top + rows + TableMetrics.bottom)
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        CGRect(origin: .zero, size: size(forWidth: max(1, proposedLineFragment.width - position.x)))
    }
}

/// The cells of one table: equal columns, text wraps. Tab, ↩ and the arrows
/// walk them; the rest is in the context menu.
/// DESIGN-TODO: tables are not in the mockup.
/// CUSTOM-VIEW: AppKit has no table that lies inside a text; the grid lines
/// are drawn, the cells are `NSTextView`s, typed in like the note itself.
final class TableView: NSView, NSTextViewDelegate {
    private(set) var rows: [[String]] = []
    private var fields: [[Cell]] = []
    var onChange: ((String) -> Void)?
    var onResize: (([[String]]) -> Void)?
    var onDelete: (() -> Void)?
    /// The caret walked out of the table: up or down.
    var onExit: ((_ down: Bool, _ x: CGFloat) -> Void)?
    private var sent = ""
    /// A selection that runs over several cells, by cell number in reading
    /// order; a selection inside one cell is that cell's own.
    private(set) var picked: [Int: NSRange] = [:] {
        didSet { redraw() }
    }
    /// The note's selection runs over the whole table.
    var covered = false {
        didSet { if covered != oldValue { redraw() } }
    }
    /// A cell took the keys: the note lets its own selection go.
    var onFocus: (() -> Void)?
    /// A pull that left the table goes on as the note's selection.
    var onSpill: ((_ down: Bool, _ point: NSPoint) -> Void)?
    var onWidths: (([[String]], [CGFloat]?) -> Void)?
    private(set) var widths: [CGFloat]?
    private lazy var addRowBar = bar(L10n.Table.addRow) { [weak self] in
        guard let self else { return }
        commit()
        addRow(at: rows.count)
        focus(row: rows.count - 1, column: 0)
    }
    private lazy var addColumnBar = bar(L10n.Table.addColumn) { [weak self] in
        guard let self else { return }
        insertColumn(at: rows.first?.count ?? 0)
    }
    private lazy var rowHandle = handle(column: false)
    private lazy var columnHandle = handle(column: true)
    private var hover: (row: Int, column: Int)?
    /// The column boundary under the pointer or being pulled.
    private var edge: Int? { didSet { if edge != oldValue { needsDisplay = true } } }
    /// Where a dragged row or column would land.
    private var drop: (column: Bool, at: Int)? { didSet { needsDisplay = true } }

    private var flat: [Cell] { fields.flatMap { $0 } }

    private func redraw() {
        flat.forEach { $0.needsDisplay = true }
    }

    private func whole(_ index: Int) -> NSRange {
        NSRange(location: 0, length: flat[index].string.utf16.count)
    }

    fileprivate func shown(in cell: Cell) -> NSRange {
        if covered { return NSRange(location: 0, length: cell.string.utf16.count) }
        guard !picked.isEmpty else { return cell.selectedRange() }
        return picked[cell.row * (rows.first?.count ?? 1) + cell.column] ?? NSRange()
    }

    /// From one caret place to another, across the cells between them.
    func select(from: (cell: Int, at: Int), to: (cell: Int, at: Int)) {
        if from.cell == to.cell {
            picked = [:]
            flat[from.cell].setSelectedRange(
                NSRange(location: min(from.at, to.at), length: abs(from.at - to.at))
            )
            return
        }
        let (a, b) = from.cell < to.cell ? (from, to) : (to, from)
        var result: [Int: NSRange] = [:]
        for index in a.cell...b.cell { result[index] = whole(index) }
        result[a.cell] = NSRange(location: a.at, length: whole(a.cell).length - a.at)
        result[b.cell] = NSRange(location: 0, length: b.at)
        flat[from.cell].setSelectedRange(NSRange(location: from.at, length: 0))
        picked = result
    }

    /// ⌘-click: the cell joins the selection or leaves it.
    func toggle(_ cell: Int) {
        if picked.isEmpty, let held = window?.firstResponder as? Cell, held.table === self,
           let index = flat.firstIndex(where: { $0 === held }), index != cell || held.selectedRange().length > 0
        {
            picked[index] = whole(index)
        }
        if picked[cell] == nil { picked[cell] = whole(cell) } else { picked[cell] = nil }
    }

    func clearSelection() {
        if !picked.isEmpty { picked = [:] }
    }

    /// Cells of one row are joined by tabs, rows by new lines.
    var pickedText: String {
        let columns = rows.first?.count ?? 1
        let cells = flat
        return Dictionary(grouping: picked.keys.sorted()) { $0 / columns }.sorted { $0.key < $1.key }
            .map { _, line in
                line.sorted().map {
                    PageMarks.markdownLines(cells[$0].attributedString().attributedSubstring(from: picked[$0]!))
                }
                    .joined(separator: "\t")
            }
            .joined(separator: "\n")
    }

    func selectTable() {
        picked = Dictionary(uniqueKeysWithValues: flat.indices.map { ($0, whole($0)) })
    }

    /// Takes the selected letters out of every cell.
    func deletePicked() {
        let cells = flat
        // ⌫ on the whole table takes the table itself.
        if picked.count == cells.count, picked.allSatisfy({ $0.value.length == whole($0.key).length }) {
            picked = [:]
            onDelete?()
            return
        }
        for (index, range) in picked {
            cells[index].textStorage?.replaceCharacters(in: range, with: "")
        }
        picked = [:]
        commit()
        onResize?(typed)
        arrange()
    }

    override var isFlipped: Bool { true }

    func load(_ markdown: String) {
        guard markdown != sent else { return }
        sent = markdown
        rows = TableMarkdown.cells(markdown)
        widths = TableMarkdown.widths(markdown)
        build()
    }

    private var typed: [[String]] {
        fields.map { $0.map { PageMarks.markdownLines($0.attributedString()) } }
    }

    /// Sends what is typed, the cell in focus included.
    func commit() {
        // Only what was typed here: a stale view must not write over the store.
        let typed = typed
        guard typed != rows else { return }
        rows = typed
        sent = TableMarkdown.text(rows, widths: widths)
        align()
        onChange?(sent)
    }

    private func build() {
        fields.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        fields = rows.enumerated().map { r, line in
            line.enumerated().map { c, value in
                let field = Cell(usingTextLayoutManager: true)
                field.table = self
                field.row = r
                field.column = c
                field.delegate = self
                NotificationCenter.default.addObserver(
                    field, selector: #selector(Cell.linkArrived), name: LinkMeta.arrived, object: nil
                )
                field.textLayoutManager?.delegate = field
                field.isRichText = false
                field.allowsUndo = false
                field.drawsBackground = false
                field.focusRingType = .none
                field.textContainerInset = .zero
                field.textContainer?.lineFragmentPadding = 0
                field.textContainer?.widthTracksTextView = true
                field.isVerticallyResizable = false
                field.insertionPointColor = Palette.textPrimary
                field.textStorage?.setAttributedString(PageMarks.shownLines(value, attributes: [:]))
                addSubview(field)
                return field
            }
        }
        align()
        hover = nil
        for control in [addRowBar, addColumnBar, rowHandle, columnHandle] {
            control.alphaValue = 0
            addSubview(control)
        }
        needsLayout = true
        needsDisplay = true
    }

    private func align() {
        let words = fields.map { $0.map(\.string) }
        for (c, _) in (rows.first ?? []).enumerated() {
            let right = TableMetrics.isNumeric(words, column: c)
            for (r, line) in fields.enumerated() where c < line.count {
                let attributes = TableMetrics.attributes(header: r == 0, right: right)
                let field = line[c]
                field.base = attributes
                field.typingAttributes = attributes
                field.dress()
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private var columnWidths: [CGFloat] {
        TableMetrics.columns(rows.first?.count ?? 1, width: bounds.width, widths: widths)
    }

    private var rowHeights: [CGFloat] {
        TableMetrics.heights(typed, width: bounds.width, widths: widths)
    }

    private var gridWidth: CGFloat { bounds.width - TableMetrics.trail }

    private func columnX(_ column: Int) -> CGFloat { columnWidths.prefix(column).reduce(0, +) }

    private func rowY(_ row: Int) -> CGFloat { TableMetrics.top + rowHeights.prefix(row).reduce(0, +) }

    private func arrange() {
        guard !fields.isEmpty, bounds.width > 0 else { return }
        let columns = columnWidths
        var y = TableMetrics.top
        for (line, height) in zip(fields, rowHeights) {
            var x: CGFloat = 0
            for (c, field) in line.enumerated() where c < columns.count {
                field.frame = NSRect(
                    x: x + TableMetrics.textInset(c),
                    y: y + (TableMetrics.rowHeight - Typography.taskLineHeight) / 2,
                    width: columns[c] - TableMetrics.textInset(c) - TableMetrics.inset,
                    height: height - TableMetrics.rowHeight + Typography.taskLineHeight
                )
                x += columns[c]
            }
            y += height
        }
        addRowBar.frame = NSRect(x: 0, y: y + 2, width: gridWidth, height: TableMetrics.bottom - 4)
        addColumnBar.frame = NSRect(
            x: gridWidth + 2, y: TableMetrics.top, width: TableMetrics.trail - 4, height: y - TableMetrics.top
        )
        placeHandles()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setStroke()
        let lines = NSBezierPath()
        let heights = rowHeights
        var y = TableMetrics.top + 0.5
        for height in heights.dropLast() {
            y += height
            lines.move(to: NSPoint(x: 0, y: y))
            lines.line(to: NSPoint(x: gridWidth, y: y))
        }
        let foot = TableMetrics.top + heights.reduce(0, +)
        if let edge {
            let x = columnX(edge).rounded() - 0.5
            lines.move(to: NSPoint(x: x, y: TableMetrics.top))
            lines.line(to: NSPoint(x: x, y: foot))
        }
        lines.stroke()
        // A frame round the grid (owner 2026-12-19).
        let frame = NSBezierPath.smooth(
            NSRect(x: 0.5, y: TableMetrics.top + 0.5, width: gridWidth - 1, height: foot - TableMetrics.top - 1),
            radius: TableMetrics.radius
        )
        frame.lineWidth = 1
        frame.stroke()
        if let drop {
            Palette.accent.setFill()
            let bar = drop.column
                ? NSRect(x: max(0, min(columnX(drop.at), gridWidth) - 1), y: TableMetrics.top, width: 2, height: foot - TableMetrics.top)
                : NSRect(x: 0, y: rowY(drop.at) - 1, width: gridWidth, height: 2)
            NSBezierPath.smooth(bar, radius: 1).fill()
        }
    }

    // MARK: - Pointer: «+» bars, handles, column widths

    private func bar(_ label: String, _ action: @escaping () -> Void) -> Bar {
        let bar = Bar()
        bar.image = NSImage(systemSymbolName: "plus", accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        bar.setAccessibilityLabel(label)
        bar.onPress = action
        return bar
    }

    private func handle(column: Bool) -> Handle {
        let handle = Handle()
        handle.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        handle.table = self
        handle.isColumn = column
        return handle
    }

    private func show(_ view: NSView, _ shown: Bool) {
        let alpha: CGFloat = shown ? 1 : 0
        guard view.alphaValue != alpha else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = Motion.Time.faster
            view.animator().alphaValue = alpha
        }
    }

    private func placeHandles() {
        guard let hover else { return }
        let columns = columnWidths
        guard hover.row < rows.count, hover.column < columns.count else { return }
        rowHandle.index = hover.row
        columnHandle.index = hover.column
        rowHandle.frame = NSRect(x: -1, y: rowY(hover.row) + rowHeights[hover.row] / 2 - 9, width: 9, height: 18)
        columnHandle.frame = NSRect(
            x: columnX(hover.column) + columns[hover.column] / 2 - 11, y: TableMetrics.top - 7, width: 22, height: 12
        )
    }

    private func boundary(at point: NSPoint) -> Int? {
        let count = rows.first?.count ?? 1
        guard count > 1, point.y >= TableMetrics.top, point.y <= rowY(rows.count) else { return nil }
        return (1..<count).first { abs(point.x - columnX($0)) <= 4 }
    }

    /// The pointer the note should set over the table's own parts.
    func cursor(at point: NSPoint) -> NSCursor? {
        if boundary(at: point) != nil { return .resizeLeftRight }
        if flat.contains(where: { $0.link(at: $0.convert(point, from: self)) != nil }) { return .pointingHand }
        let over = [addRowBar, addColumnBar, rowHandle, columnHandle].contains {
            $0.alphaValue > 0 && $0.frame.contains(point)
        }
        return over ? .arrow : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = index(under: point).map { $0 / max(1, rows.first?.count ?? 1) } ?? 0
        let column = index(under: point).map { $0 % max(1, rows.first?.count ?? 1) } ?? 0
        hover = (row, column)
        placeHandles()
        edge = boundary(at: point)
        let inside = point.x < gridWidth && point.y >= 0 && point.y < rowY(rows.count)
        show(rowHandle, inside)
        show(columnHandle, inside)
        show(addRowBar, point.y >= rowY(rows.count - 1))
        show(addColumnBar, point.x >= gridWidth - (columnWidths.last ?? 0) / 2)
    }

    override func mouseExited(with event: NSEvent) {
        edge = nil
        for control in [addRowBar, addColumnBar, rowHandle, columnHandle] { show(control, false) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if boundary(at: local) != nil { return self }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let edge = boundary(at: convert(event.locationInWindow, from: nil)) else {
            return super.mouseDown(with: event)
        }
        commit()
        var columns = columnWidths
        let pair = columns[edge - 1] + columns[edge]
        let start = columnX(edge - 1)
        let least = min(56, pair / 2)
        self.edge = edge
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            NSCursor.resizeLeftRight.set()
            columns[edge - 1] = min(pair - least, max(least, convert(next.locationInWindow, from: nil).x - start))
            columns[edge] = pair - columns[edge - 1]
            widths = columns.map { $0 / gridWidth }
            onWidths?(typed, widths)
            arrange()
        }
        store()
    }

    private func store() {
        sent = TableMarkdown.text(rows, widths: widths)
        onChange?(sent)
    }

    // MARK: - Rows and columns

    private func insertColumn(at index: Int, copying: Int? = nil) {
        commit()
        for r in rows.indices { rows[r].insert(copying.map { rows[r][$0] } ?? "", at: index) }
        if var old = widths {
            old.insert(1 / CGFloat(old.count), at: index)
            let sum = old.reduce(0, +)
            widths = old.map { $0 / sum }
        }
        reshaped()
    }

    private func removeColumn(_ index: Int) {
        commit()
        for r in rows.indices { rows[r].remove(at: index) }
        if var old = widths {
            old.remove(at: index)
            let sum = old.reduce(0, +)
            widths = old.map { $0 / sum }
        }
        reshaped()
    }

    /// Puts row or column `from` in front of `to`.
    func move(column: Bool, from: Int, to: Int) {
        guard to != from, to != from + 1 else { return }
        commit()
        func moved<Item>(_ list: [Item]) -> [Item] {
            var list = list
            let item = list.remove(at: from)
            list.insert(item, at: to > from ? to - 1 : to)
            return list
        }
        if column {
            rows = rows.map(moved)
            widths = widths.map(moved)
        } else {
            rows = moved(rows)
        }
        reshaped()
    }

    fileprivate func pull(_ handle: Handle, with event: NSEvent) {
        guard let window else { return }
        let column = handle.isColumn
        let from = handle.index
        var dragged = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = convert(next.locationInWindow, from: nil)
            if next.type == .leftMouseUp {
                let target = drop?.at
                drop = nil
                if !dragged {
                    menu(column: column, at: from).popUp(positioning: nil, at: NSPoint(x: 0, y: handle.bounds.maxY + 4), in: handle)
                } else if let target {
                    move(column: column, from: from, to: target)
                }
                return
            }
            if !dragged, hypot(next.locationInWindow.x - event.locationInWindow.x,
                               next.locationInWindow.y - event.locationInWindow.y) < 4 { continue }
            dragged = true
            NSCursor.closedHand.set()
            let count = column ? rows[0].count : rows.count
            let middles = (0..<count).map {
                column ? columnX($0) + columnWidths[$0] / 2 : rowY($0) + rowHeights[$0] / 2
            }
            drop = (column, middles.filter { $0 < (column ? point.x : point.y) }.count)
        }
    }

    private func item(_ menu: NSMenu, _ title: String, _ enabled: Bool = true, _ action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: enabled ? #selector(picked(_:)) : nil, keyEquivalent: "")
        item.target = self
        item.representedObject = action
        menu.addItem(item)
    }

    /// The menu of a handle.
    func menu(column: Bool, at index: Int) -> NSMenu {
        let menu = NSMenu()
        if column {
            item(menu, L10n.Table.addColumnLeft) { [weak self] in self?.insertColumn(at: index) }
            item(menu, L10n.Table.addColumn) { [weak self] in self?.insertColumn(at: index + 1) }
            item(menu, L10n.Table.duplicate) { [weak self] in self?.insertColumn(at: index + 1, copying: index) }
            item(menu, L10n.Table.clear) { [weak self] in
                guard let self else { return }
                commit()
                for r in rows.indices { rows[r][index] = "" }
                reshaped()
            }
            menu.addItem(.separator())
            item(menu, L10n.Table.deleteColumn, rows[0].count > 1) { [weak self] in self?.removeColumn(index) }
        } else {
            item(menu, L10n.Table.addRowAbove) { [weak self] in
                self?.commit()
                self?.addRow(at: index)
            }
            item(menu, L10n.Table.addRow) { [weak self] in
                self?.commit()
                self?.addRow(at: index + 1)
            }
            item(menu, L10n.Table.duplicate) { [weak self] in
                guard let self else { return }
                commit()
                rows.insert(rows[index], at: index + 1)
                reshaped()
            }
            item(menu, L10n.Table.clear) { [weak self] in
                guard let self else { return }
                commit()
                rows[index] = rows[index].map { _ in "" }
                reshaped()
            }
            menu.addItem(.separator())
            item(menu, L10n.Table.deleteRow, rows.count > 1) { [weak self] in
                self?.commit()
                self?.rows.remove(at: index)
                self?.reshaped()
            }
        }
        item(menu, L10n.Table.delete) { [weak self] in self?.onDelete?() }
        return menu
    }

    @objc private func picked(_ item: NSMenuItem) {
        (item.representedObject as? () -> Void)?()
    }

    // MARK: - Keys

    func focus(row: Int, column: Int, atEnd: Bool = true) {
        guard fields.indices.contains(row), fields[row].indices.contains(column) else { return }
        let field = fields[row][column]
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: atEnd ? field.string.utf16.count : 0, length: 0))
    }

    /// Into a row from above or below, under the same `x` (the window's).
    func focus(row: Int, column: Int? = nil, x: CGFloat, last: Bool) {
        guard fields.indices.contains(row) else { return }
        let local = convert(NSPoint(x: x, y: 0), from: nil).x
        let column = column ?? (0..<fields[row].count).last { columnX($0) <= local } ?? 0
        let field = fields[row][column]
        window?.makeFirstResponder(field)
        field.place(x: x, last: last)
    }

    func focusEdge(last: Bool, x: CGFloat) {
        focus(row: last ? fields.count - 1 : 0, x: x, last: last)
    }

    private func addRow(at index: Int) {
        rows.insert(Array(repeating: "", count: rows.first?.count ?? 1), at: index)
        reshaped()
    }

    private func reshaped() {
        sent = TableMarkdown.text(rows, widths: widths)
        build()
        onChange?(sent)
        onResize?(rows)
    }

    fileprivate func index(under point: NSPoint) -> Int? {
        let count = rows.first?.count ?? 1
        let column = (0..<count).last { columnX($0) <= point.x } ?? 0
        var y = TableMetrics.top
        var row = 0
        for height in rowHeights {
            y += height
            if point.y < y { break }
            row += 1
        }
        return min(rows.count - 1, row) * count + column
    }

    /// A press and pull: inside one cell it selects letters, past it the run
    /// goes on through the cells in reading order.
    fileprivate func track(_ cell: Cell, with event: NSEvent) {
        guard let window, let start = flat.firstIndex(where: { $0 === cell }) else { return }
        clearSelection()
        window.makeFirstResponder(cell)
        func place(_ index: Int, _ point: NSPoint) -> Int {
            let field = flat[index]
            return field.characterIndexForInsertion(at: field.convert(point, from: nil))
        }
        let from = (cell: start, at: place(start, event.locationInWindow))
        select(from: from, to: from)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let here = convert(next.locationInWindow, from: nil)
            if here.y < 0 || here.y > bounds.maxY {
                clearSelection()
                onSpill?(here.y > bounds.maxY, next.locationInWindow)
                return
            }
            guard let index = index(under: here) else { continue }
            select(from: from, to: (index, place(index, next.locationInWindow)))
        }
    }

    func textDidChange(_ notification: Notification) {
        if let cell = notification.object as? Cell, !cell.hasMarkedText() {
            cell.formMark()
            cell.formLinks(all: false)
            cell.dress()
        }
        onResize?(typed)
        arrange()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let cell = textView as? Cell, !textView.hasMarkedText() else { return false }
        if !picked.isEmpty, NSStringFromSelector(selector).hasPrefix("move")
            || selector == #selector(NSResponder.cancelOperation(_:))
        {
            clearSelection()
        }
        if selector == #selector(NSResponder.insertLineBreak(_:))
            || selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || (selector == #selector(NSResponder.insertNewline(_:))
                && NSApp.currentEvent?.type == .keyDown && NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        {
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        }
        let x = cell.caretX
        var row = cell.row
        var column = cell.column
        let columns = rows[row].count
        let caret = textView.selectedRange()
        var atEnd = true
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            column += 1
            if column == columns { (row, column) = (row + 1, 0) }
        case #selector(NSResponder.insertBacktab(_:)):
            column -= 1
            if column < 0 { (row, column) = (row - 1, columns - 1) }
        case #selector(NSResponder.insertNewline(_:)):
            row += 1
        case #selector(NSResponder.moveUp(_:)) where cell.caretOnEdgeLine(last: false):
            row -= 1
        case #selector(NSResponder.moveDown(_:)) where cell.caretOnEdgeLine(last: true):
            row += 1
        case #selector(NSResponder.moveLeft(_:)) where caret == NSRange(location: 0, length: 0):
            column -= 1
            if column < 0 { (row, column) = (row - 1, columns - 1) }
        case #selector(NSResponder.moveRight(_:))
            where caret == NSRange(location: textView.string.utf16.count, length: 0):
            column += 1
            atEnd = false
            if column == columns { (row, column) = (row + 1, 0) }
        case #selector(NSResponder.cancelOperation(_:)):
            window?.makeFirstResponder(superview)
            return true
        default:
            return false
        }
        commit()
        if row < 0 {
            onExit?(false, x)
        } else if row == rows.count {
            // ↩ and Tab grow the table; the arrows leave it.
            if [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveRight(_:))].contains(selector) {
                onExit?(true, x)
            } else {
                addRow(at: row)
                focus(row: row, column: column)
            }
        } else if selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)) {
            focus(row: row, column: column, x: x, last: selector == #selector(NSResponder.moveUp(_:)))
        } else {
            focus(row: row, column: column, atEnd: atEnd)
        }
        return true
    }

    final class Cell: NSTextView, NSTextLayoutManagerDelegate {
        override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
            UpdateLock.allowsEdit() && super.shouldChangeText(in: range, replacementString: replacementString)
        }

        weak var table: TableView?
        var row = 0
        var column = 0
        var base: [NSAttributedString.Key: Any] = [:]
        /// A single letter is being typed, not deleted or pasted.
        private var typed = false

        /// The column's plain dress, the marks over it; the marks stay.
        func dress() {
            guard let textStorage, !hasMarkedText() else { return }
            textStorage.beginEditing()
            textStorage.addAttributes(base, range: NSRange(location: 0, length: textStorage.length))
            PageMarks.dress(textStorage)
            textStorage.endEditing()
        }

        /// The closing sign of a mark has just been typed.
        func formMark() {
            guard typed, let textStorage, selectedRange().length == 0 else { return }
            typed = false
            let text = string as NSString
            let caret = selectedRange().location
            let line = text.lineRange(for: NSRange(location: caret, length: 0)).location
            let head = textStorage.attributedSubstring(from: NSRange(location: line, length: caret - line))
            guard let found = PageMarks.typed(head, attributes: base) else { return }
            textStorage.replaceCharacters(
                in: NSRange(location: line + found.range.location, length: found.range.length), with: found.shown
            )
            setSelectedRange(NSRange(location: line + found.range.location + found.shown.length, length: 0))
            typingAttributes = base
        }

        func link(at point: NSPoint) -> URL? {
            textStorage.map(PageLinks.chips)?.first { link in
                PageLinks.plates(self, link.range).contains { $0.contains(point) }
            }?.url
        }

        /// Finished addresses become chips, as in the note.
        func formLinks(all: Bool) {
            guard let textStorage, !hasMarkedText(), selectedRange().length == 0 else { return }
            let length = textStorage.length
            let caret = PageLinks.form(textStorage, attributes: base, caret: selectedRange().location, all: all)
            guard textStorage.length != length else { return }
            setSelectedRange(NSRange(location: caret, length: 0))
        }

        @objc func linkArrived() {
            guard let textStorage, !hasMarkedText() else { return }
            let selection = selectedRange()
            PageLinks.refresh(textStorage, attributes: base)
            setSelectedRange(selection)
            needsDisplay = true
        }

        /// The selection with its signs, as the note copies it.
        private var spelled: String? {
            guard let textStorage, selectedRange().length > 0 else { return nil }
            let markdown = PageMarks.markdownLines(textStorage.attributedSubstring(from: selectedRange()))
            return markdown == (string as NSString).substring(with: selectedRange()) ? nil : markdown
        }

        override func paste(_ sender: Any?) {
            guard !hasMarkedText(), let text = Clipboard.board.string(forType: .string) else {
                return super.paste(sender)
            }
            let shown = PageMarks.shownLines(text, attributes: base)
            guard shown.string != text else { return super.paste(sender) }
            insertText(shown, replacementRange: selectedRange())
        }

        // The note's own selection, not the system's.
        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            PageLinks.drawPlates(in: self, hovered: nil)
            SoftSelection.fill(
                SoftSelection.rects(self, table?.shown(in: self) ?? selectedRange()),
                SoftSelection.ink(in: window)
            )
        }

        override func setSelectedRanges(
            _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
        ) {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            SoftSelection.hush(self)
            needsDisplay = true
            typingAttributes = base
            if let textStorage, selectedRange().length == 0 {
                let spans = PageMarks.typing(textStorage, at: selectedRange().location)
                if !spans.isEmpty { typingAttributes[PageMarks.key] = spans }
            }
        }

        override func didAddSubview(_ subview: NSView) {
            super.didAddSubview(subview)
            SoftSelection.hush(self)
        }

        override func becomeFirstResponder() -> Bool {
            table?.onFocus?()
            return super.becomeFirstResponder()
        }

        override func mouseDown(with event: NSEvent) {
            guard let table else { return super.mouseDown(with: event) }
            // A click without a pull opens the link, as in the note.
            if event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]),
               let url = link(at: convert(event.locationInWindow, from: nil)), let window
            {
                while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                    if next.type == .leftMouseUp {
                        NSWorkspace.shared.open(url)
                        return
                    }
                    if hypot(next.locationInWindow.x - event.locationInWindow.x,
                             next.locationInWindow.y - event.locationInWindow.y) > 3 { break }
                }
            }
            if event.modifierFlags.contains(.command) {
                table.toggle(row * table.rows[0].count + column)
                window?.makeFirstResponder(self)
            } else if event.clickCount > 1 || event.modifierFlags.contains(.shift) {
                table.clearSelection()
                super.mouseDown(with: event)
            } else {
                table.track(self, with: event)
            }
        }

        private var many: TableView? { table.flatMap { $0.picked.isEmpty ? nil : $0 } }

        /// ⌘A takes the cell; once more, the whole table.
        override func selectAll(_ sender: Any?) {
            guard let table, selectedRange().length == string.utf16.count else {
                return super.selectAll(sender)
            }
            table.selectTable()
        }

        override func copy(_ sender: Any?) {
            guard let many else {
                let markdown = spelled
                super.copy(sender)
                if let markdown {
                    Clipboard.board.clearContents()
                    Clipboard.board.setString(markdown, forType: .string)
                }
                return
            }
            Clipboard.board.clearContents()
            Clipboard.board.setString(many.pickedText, forType: .string)
        }

        override func cut(_ sender: Any?) {
            guard let many else {
                let markdown = spelled
                super.cut(sender)
                if let markdown {
                    Clipboard.board.clearContents()
                    Clipboard.board.setString(markdown, forType: .string)
                }
                return
            }
            copy(sender)
            many.deletePicked()
        }

        override func deleteBackward(_ sender: Any?) {
            if let many { many.deletePicked() } else { super.deleteBackward(sender) }
        }

        override func deleteForward(_ sender: Any?) {
            if let many { many.deletePicked() } else { super.deleteForward(sender) }
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            many?.deletePicked()
            typed = (string as? String)?.count == 1
            defer { typed = false }
            super.insertText(string, replacementRange: replacementRange)
        }

        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if many != nil, item.action == #selector(copy(_:)) || item.action == #selector(cut(_:)) {
                return true
            }
            return super.validateUserInterfaceItem(item)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            guard let table else { return menu }
            for (index, title) in [(row, L10n.Table.rowMenu), (column, L10n.Table.columnMenu)].enumerated() {
                let item = NSMenuItem(title: title.1, action: nil, keyEquivalent: "")
                item.submenu = table.menu(column: index == 1, at: title.0)
                menu.insertItem(item, at: index)
            }
            menu.insertItem(.separator(), at: 2)
            return menu
        }

        override func resignFirstResponder() -> Bool {
            formLinks(all: true)
            table?.commit()
            setSelectedRange(NSRange(location: 0, length: 0))
            DispatchQueue.main.async { [weak self] in
                guard let self, let table, (window?.firstResponder as? Cell)?.table !== table else { return }
                table.clearSelection()
            }
            return super.resignFirstResponder()
        }

        var caretX: CGFloat { caretWindowX }

        func place(x: CGFloat, last: Bool) { placeCaret(windowX: x, lastLine: last) }

        func caretOnEdgeLine(last: Bool) -> Bool {
            guard selectedRange().length == 0 else { return false }
            let edge = NSRange(location: last ? string.utf16.count : 0, length: 0)
            let here = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
            return abs(here.minY - firstRect(forCharacterRange: edge, actualRange: nil).minY) < 5
        }

        /// Glyphs sit in their line as in the note.
        nonisolated func textLayoutManager(
            _ textLayoutManager: NSTextLayoutManager,
            textLayoutFragmentFor location: any NSTextLocation,
            in textElement: NSTextElement
        ) -> NSTextLayoutFragment {
            CenteredTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }
    }
}

/// A quiet «+» along an edge of the table.
private final class Bar: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = Palette.iconRest
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        target = self
        super.action = #selector(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var onPress: (() -> Void)?
    @objc private func press() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        super.draw(dirtyRect)
    }
}

/// The grip of a row or a column: a click opens its menu, a pull moves it.
fileprivate final class Handle: NSButton {
    weak var table: TableView?
    var isColumn = false
    var index = 0

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = Palette.iconRest
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        layer?.backgroundColor = NSColor.tertiarySystemFill.cgColor
        super.draw(dirtyRect)
    }

    override func mouseDown(with event: NSEvent) { table?.pull(self, with: event) }
}

extension NSTextView {
    /// The caret's place across the window, for carrying it into another text.
    var caretWindowX: CGFloat {
        guard let window else { return 0 }
        let rect = firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: nil)
        return window.convertFromScreen(rect).minX
    }

    /// The caret is on the first (or last) line as drawn, wrapping included.
    func caretOnLine(last: Bool) -> Bool {
        guard selectedRange().length == 0 else { return false }
        let edge = NSRange(location: last ? (string as NSString).length : 0, length: 0)
        let here = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        return abs(here.minY - firstRect(forCharacterRange: edge, actualRange: nil).minY) < 5
    }

    /// The caret on the first or last line, under `windowX`.
    func placeCaret(windowX: CGFloat, lastLine: Bool) {
        guard let window else { return }
        let edge = NSRange(location: lastLine ? (string as NSString).length : 0, length: 0)
        let line = window.convertFromScreen(firstRect(forCharacterRange: edge, actualRange: nil))
        let point = convert(NSPoint(x: windowX, y: line.midY), from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
    }
}

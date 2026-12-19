import YattFFIBindings

/// The only things that differ between board columns. `ColumnView` renders
/// every column from one template driven by this value, and the board builds
/// the columns in a loop over `ColumnId.all`: adding or reordering a column
/// changes the table below and the `ColumnId` enum, never the layout code.
///
/// Which tasks fall into a column is *not* presentation: that rule lives in
/// the Rust core (a task's column is its status). The placeholder line is the
/// one per-column UI rule the mock has, kept here next to the title and icon.
public struct ColumnPresentation: Equatable, Sendable {
    public let id: ColumnId
    public let title: String
    /// SF Symbol name from `design/tokens.md` §2 (owner 2026-12-12: все
    /// иконки — нативные SF Symbols через `NSImage(systemSymbolName:)`,
    /// PUA-кодпоинты удалены — кодпоинты зависят от установленного шрифта).
    public let symbol: String
    /// The virtual «Type new task» line, shown only by the first column.
    public let showsPlaceholder: Bool

    public init(id: ColumnId, title: String, symbol: String, showsPlaceholder: Bool) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.showsPlaceholder = showsPlaceholder
    }
}

/// The columns of the main space, which every board has had from the start.
public extension ColumnId {
    static let backlog = ColumnId(value: "backlog")
    static let inProgress = ColumnId(value: "in_progress")
    static let review = ColumnId(value: "review")
    static let done = ColumnId(value: "done")
}

/// Column presentation helpers on top of the FFI `ColumnId`. The Rust core is
/// the only owner of columns and tasks; Swift keeps no model of its own.
public extension ColumnId {
    /// The open board's columns, in display order. Set from the core by the
    /// store (on the main thread) before any view is built.
    nonisolated(unsafe) static var presentations: [ColumnPresentation] = [
        ColumnPresentation(id: .backlog, title: L10n.Column.backlog, symbol: SymbolName.tray, showsPlaceholder: true),
        ColumnPresentation(id: .inProgress, title: L10n.Column.inProgress, symbol: SymbolName.hammer, showsPlaceholder: false),
        ColumnPresentation(id: .review, title: L10n.Column.review, symbol: SymbolName.eyes, showsPlaceholder: false),
        ColumnPresentation(id: .done, title: L10n.Column.done, symbol: SymbolName.checkmarkCircle, showsPlaceholder: false),
    ]

    /// Shows `columns` on the board.
    static func show(_ columns: [ColumnInfo]) {
        presentations = columns.enumerated().map { index, column in
            ColumnPresentation(
                id: column.id,
                title: column.name,
                symbol: column.icon,
                showsPlaceholder: index == 0
            )
        }
    }

    static var all: [ColumnId] { presentations.map(\.id) }

    var index: Int {
        Self.all.firstIndex(of: self) ?? 0
    }

    /// The template row for this column.
    var presentation: ColumnPresentation {
        Self.presentations[index]
    }
}

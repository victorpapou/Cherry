import AppKit
import SwiftUI
import YattFFIBindings
import CherryUI

/// The block of properties under a page's title, as Notion has it (owner
/// 2026-12-19): where the task stands, its parent, the due date, the time
/// counted and why it is or is not being counted now.
// DESIGN-TODO: the block is not in Sketch.
struct TaskProps: Equatable {
    var columns: [(id: ColumnId, name: String)] = []
    var column = ""
    var parent: (taskId: String, title: String)?
    var due: Date?
    var overdue = false
    var time = ""
    var timeNote: String?
    var copy = ""
    var created: String?

    /// The heading and the rows under it; nothing at all with every row hidden.
    @MainActor
    var height: CGFloat {
        let layout = PropsLayout.shared
        let rows = layout.visible(self).count
        guard rows > 0 else { return 0 }
        return Self.lead + CGFloat(layout.folded ? 1 : rows + 1) * Self.row + Self.tail
    }
    /// The air between the title and the properties.
    static let lead: CGFloat = 6
    /// The air under them (owner 2026-12-22).
    static let tail = Layout.panePropsTail
    static let row: CGFloat = 24
    /// The hover plates stand this far past the page's edge, so that the
    /// signs themselves lie on it.
    static let bleed: CGFloat = 6

    func has(_ kind: PropKind) -> Bool {
        switch kind {
        case .parent: parent != nil
        case .created: created != nil
        case .column, .due, .time: true
        }
    }

    static func == (a: TaskProps, b: TaskProps) -> Bool {
        a.columns.map(\.id) == b.columns.map(\.id) && a.columns.map(\.name) == b.columns.map(\.name)
            && a.column == b.column && a.parent?.taskId == b.parent?.taskId && a.parent?.title == b.parent?.title
            && a.due == b.due && a.overdue == b.overdue && a.time == b.time && a.timeNote == b.timeNote
            && a.copy == b.copy && a.created == b.created
    }

    @MainActor
    static func make(taskId: String, store: BoardStore) -> TaskProps? {
        for column in ColumnId.all {
            let rows = store.snapshot(column)
            guard let row = rows.first(where: { $0.taskId == taskId }) else { continue }
            let space = store.spaces.first { $0.columns.contains { $0.id == column } }
            var props = TaskProps()
            props.columns = (space?.columns ?? []).map { ($0.id, $0.name) }
            props.column = props.columns.first { $0.id == column }?.name ?? ""
            var top = row
            while let up = top.parent, let found = rows.first(where: { $0.id == up }) { top = found }
            if let parent = row.parent.flatMap({ id in rows.first { $0.id == id } }) {
                props.parent = (parent.taskId, parent.title)
            }
            props.due = row.due.flatMap(day.date(from:))
            props.overdue = !row.done && props.due.map { $0 < Calendar.current.startOfDay(for: Date()) } == true

            let time = store.core.taskTime(taskId: taskId)
            let today = spent(time.todayMs)
            let total = spent(time.totalMs)
            props.time = time.todayMs > 0 ? L10n.Props.timeToday(total, today) : total
            props.copy = L10n.Detail.copy(today, total)
            props.timeNote = note(row: row, top: top, column: column, space: space, store: store)
            props.created = created(taskId).map { date($0) }
            return props
        }
        return nil
    }

    /// Anything under a minute is said, not rounded away.
    static func spent(_ ms: Int64) -> String {
        ms > 0 && ms < 60_000 ? L10n.Props.underMinute : DayLog.text(DayLog.minutes(Int(ms), step: 0))
    }

    /// The core's rule, in words: a running timer counts the top-level tasks
    /// of one column of its space.
    @MainActor
    private static func note(
        row: TaskRow, top: TaskRow, column: ColumnId, space: SpaceInfo?, store: BoardStore
    ) -> String? {
        if row.parent != nil { return L10n.Props.countedOnParent(top.title) }
        let timer = store.core.loadedTimerState()
        let counting = timer.mode == .stopwatch || timer.phase == .work
        if timer.isRunning, counting, timer.activeTaskIds.contains(row.taskId) { return L10n.Props.counting }
        let tracked = space?.tracked ?? store.settings.workingColumn
        // Which column counts is not worth a line (owner 2026-12-19).
        if tracked != column { return nil }
        if timer.isRunning, let running = store.core.runningSpace(), running != space?.id,
           let name = store.spaces.first(where: { $0.id == running })?.name
        {
            return L10n.Props.otherSpace(name)
        }
        return timer.isRunning ? L10n.Props.onBreak : L10n.Props.notRunning
    }

    /// How the core keeps a due date.
    static let day: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: L10n.locale)))
            // «19 дек 2026»: no dot, no «г.».
            .replacingOccurrences(of: " г.", with: "")
            .replacingOccurrences(of: "\u{202f}г.", with: "")
            .replacingOccurrences(of: "\u{a0}г.", with: "")
            .replacingOccurrences(of: ".", with: "")
    }

    /// A `TaskId` is a ULID: its first ten characters are the moment it was made.
    static func created(_ taskId: String) -> Date? {
        let digits = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard taskId.count == 26 else { return nil }
        var ms = 0
        for letter in taskId.prefix(10) {
            guard let value = digits.firstIndex(of: letter) else { return nil }
            ms = ms * 32 + value
        }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }
}

/// What a task's page tells about it.
enum PropKind: String, Codable, CaseIterable {
    case column, parent, due, time, created

    var title: String {
        switch self {
        case .column: L10n.Props.column
        case .parent: L10n.Props.parent
        case .due: L10n.Props.due
        case .time: L10n.Props.time
        case .created: L10n.Props.created
        }
    }

    var symbol: String {
        switch self {
        case .column: "square.split.2x1"
        case .parent: "arrow.turn.left.up"
        case .due: "calendar"
        case .time: "clock"
        case .created: "plus.circle"
        }
    }
}

struct PropItem: Codable, Equatable {
    var kind: PropKind
    /// SF Symbol chosen by hand; the kind's own without one.
    var icon: String?
    var hidden = false

    var symbol: String { icon ?? kind.symbol }
}

/// The order, the signs and the choice of properties, one for every page
/// (owner 2026-12-22: «пропы должны настраиваться в настройках доски»).
@MainActor
final class PropsLayout: ObservableObject {
    static let shared = PropsLayout()
    static let changed = Notification.Name("CherryPropsLayout")
    private static let key = "cherry.props"
    private static let foldKey = "cherry.propsFolded"

    @Published var items: [PropItem] {
        didSet {
            guard items != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    @Published var folded: Bool {
        didSet {
            guard folded != oldValue else { return }
            UserDefaults.standard.set(folded, forKey: Self.foldKey)
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([PropItem].self, from: $0) }
        items = Self.whole(saved ?? [])
        folded = UserDefaults.standard.bool(forKey: Self.foldKey)
    }

    /// Every kind once: a newer version's properties join at the end.
    static func whole(_ items: [PropItem]) -> [PropItem] {
        var seen: Set<PropKind> = []
        let known = items.filter { seen.insert($0.kind).inserted }
        return known + PropKind.allCases.filter { !seen.contains($0) }.map { PropItem(kind: $0) }
    }

    /// The rows a task's page shows.
    func visible(_ props: TaskProps) -> [PropItem] { items.filter { !$0.hidden && props.has($0.kind) } }

    /// Puts `kind` at `index` among `shown`; the rest keep their slots.
    func move(_ kind: PropKind, to index: Int, among shown: [PropKind]) {
        var order = shown
        guard let from = order.firstIndex(of: kind), order.indices.contains(index), from != index else { return }
        order.insert(order.remove(at: from), at: index)
        let by = Dictionary(uniqueKeysWithValues: items.map { ($0.kind, $0) })
        var next = order.makeIterator()
        items = items.map { item in
            shown.contains(item.kind) ? next.next().flatMap { by[$0] } ?? item : item
        }
    }

    func edit(_ kind: PropKind, _ change: (inout PropItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.kind == kind }) else { return }
        change(&items[index])
    }
}

/// A row carried up or down by the hand: it follows the pointer, the others
/// make way.
struct RowCarry {
    var kind: PropKind
    /// Where the row stood when it was picked up.
    var from: Int
    var way: CGFloat

    @MainActor
    mutating func pull(_ way: CGFloat, step: CGFloat, among shown: [PropKind]) {
        // The row stays among the others: dragged past the block's end it was
        // cut off (owner 2026-12-23).
        self.way = min(max(way, -CGFloat(from) * step), CGFloat(shown.count - 1 - from) * step)
        let to = min(max(from + Int((self.way / step).rounded()), 0), shown.count - 1)
        withAnimation(.smooth(duration: Motion.Time.fast)) {
            PropsLayout.shared.move(kind, to: to, among: shown)
        }
    }

    /// How far off its present place the row is held.
    func offset(at index: Int, step: CGFloat) -> CGFloat { way - CGFloat(index - from) * step }
}

/// The signs to choose from, and a way to put the property away.
struct PropIconPicker: View {
    let item: PropItem
    let done: () -> Void

    private static let signs = [
        "tag", "star", "flag", "bolt", "bookmark", "person", "folder", "bell", "hourglass", "timer",
        "target", "lightbulb", "paperclip", "link", "number", "checkmark.circle", "sparkles",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 2), count: 6), spacing: 2) {
                ForEach([item.kind.symbol] + Self.signs, id: \.self) { name in
                    Button {
                        PropsLayout.shared.edit(item.kind) { $0.icon = name == item.kind.symbol ? nil : name }
                        done()
                    } label: {
                        PropertyCell(inset: 0, height: 28, lit: name == item.symbol) {
                            Image(systemName: name).frame(width: 28)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                }
            }
            Divider()
            Button {
                done()
                PropsLayout.shared.edit(item.kind) { $0.hidden = true }
            } label: {
                PropertyCell(height: 26) {
                    Image(systemName: "eye.slash").frame(width: 16)
                    Text(L10n.Props.hide)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: Typography.propSize))
        .padding(8)
        .fixedSize()
    }
}

struct TaskPropsView: View {
    let props: TaskProps
    /// Where the task's title starts: the heading and the names stand on it
    /// (owner 2026-12-23).
    let titleStep: CGFloat
    let move: (ColumnId) -> Void
    let setDue: (Date?) -> Void
    let openParent: (String) -> Void
    /// The note as a Markdown file.
    let export: () -> Void
    @ObservedObject private var layout = PropsLayout.shared
    @State private var picking = false
    @State private var carry: RowCarry?
    @State private var dressing: PropKind?
    @State private var over = false
    @State private var onHeading = false
    /// The row whose sign and name are under the pointer: its sign is the handle.
    @State private var grip: PropKind?

    var body: some View {
        let shown = layout.visible(props)
        VStack(alignment: .leading, spacing: 0) {
            // Unfolded, the rows speak for themselves (owner 2026-12-22): the
            // heading keeps its place and shows under the pointer.
            if !shown.isEmpty { heading.opacity(layout.folded || over ? 1 : 0) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.kind) { index, item in
                    row(item, at: index, among: shown.map(\.kind))
                }
            }
            .opacity(layout.folded ? 0 : 1)
            .animation(.smooth(duration: Motion.Time.normal), value: layout.folded)
            .allowsHitTesting(!layout.folded)
            .accessibilityHidden(layout.folded)
        }
        .font(.system(size: Typography.propSize))
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        // The page gives and takes the room; the rows are cut by its edge.
        .clipped()
        .contentShape(Rectangle())
        .onHover { now in withAnimation(.smooth(duration: Motion.Time.faster)) { over = now } }
    }

    private static let sign: CGFloat = 12
    private static let signGap: CGFloat = 7
    private static let rowSign: CGFloat = 16
    private static let rowSignGap = signGap - (rowSign - sign) / 2

    private var heading: some View {
        HStack(spacing: 0) {
            title
            Button(action: export) {
                PropertyCell { Image(systemName: "square.and.arrow.up") }
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.Props.export)
            .accessibilityLabel(L10n.Props.export)
        }
        .frame(height: TaskProps.row)
        // Sign and word together start where the title's words do.
        .padding(.leading, titleStep)
    }

    private var title: some View {
        Button { layout.folded.toggle() } label: {
            PropertyCell(inset: TaskProps.bleed, gap: Self.signGap) {
                Text(L10n.Props.title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(layout.folded ? -90 : 0))
                    .animation(.smooth(duration: Motion.Time.normal), value: layout.folded)
                    // Folded and left alone, the word stands by itself
                    // (owner 2026-12-23).
                    .opacity(layout.folded && !onHeading ? 0 : 1)
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .onHover { now in withAnimation(.smooth(duration: Motion.Time.faster)) { onHeading = now } }
        .accessibilityValue(layout.folded ? "0" : "1")
    }

    @ViewBuilder private func value(_ kind: PropKind) -> some View {
        switch kind {
        case .column:
            Menu {
                ForEach(props.columns, id: \.id) { column in
                    Button(column.name) { move(column.id) }
                }
            } label: {
                PropertyCell { Text(props.column) }
            }
            .propertyMenu()
        case .parent:
            if let parent = props.parent {
                Button { openParent(parent.taskId) } label: {
                    PropertyCell {
                        Text(parent.title.isEmpty ? L10n.Props.untitled : parent.title).underline()
                    }
                }
                .buttonStyle(.plain)
            }
        case .due: due
        case .time:
            // The whole value is the copy button, as a Notion cell is.
            CopyCell(text: props.copy) {
                Text(props.time).monospacedDigit()
                if let note = props.timeNote {
                    Text(note).foregroundStyle(.tertiary).help(note)
                }
            }
        case .created:
            if let created = props.created { PropertyCell { Text(created) } }
        }
    }

    private var due: some View {
        Menu {
            Button(L10n.Common.today) { setDue(Date()) }
            Button(L10n.Props.tomorrow) { setDue(in: 1) }
            Button(L10n.Props.inWeek) { setDue(in: 7) }
            Button(L10n.Props.pickDate) { picking = true }
            if props.due != nil {
                Divider()
                Button(L10n.Props.noDue) { setDue(nil) }
            }
        } label: {
            PropertyCell {
                if let due = props.due {
                    Text(TaskProps.date(due))
                        .foregroundStyle(props.overdue ? Color(nsColor: .systemRed) : Color.primary)
                } else {
                    Text(L10n.Props.empty).foregroundStyle(.tertiary)
                }
            }
        }
        .propertyMenu()
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            DatePicker("", selection: Binding(
                get: { props.due ?? Date() },
                set: { setDue($0); picking = false }
            ), displayedComponents: .date)
            .datePickerStyle(.graphical).labelsHidden().padding(8)
        }
    }

    private func setDue(in days: Int) {
        setDue(Calendar.current.date(byAdding: .day, value: days, to: Date()))
    }

    private func pull(_ item: PropItem, at index: Int, among shown: [PropKind]) -> PullArea {
        PullArea(
            click: { dressing = item.kind },
            pull: { way in
                var now = carry ?? RowCarry(kind: item.kind, from: index, way: 0)
                now.pull(way, step: TaskProps.row, among: shown)
                carry = now
            },
            end: { withAnimation(.smooth(duration: Motion.Time.normal)) { carry = nil } }
        )
    }

    private func row(_ item: PropItem, at index: Int, among shown: [PropKind]) -> some View {
        let held = carry?.kind == item.kind
        return HStack(spacing: 2) {
            // A click dresses the property, a pull carries it, as in Notion.
            PropertyCell(inset: TaskProps.bleed, lit: held || dressing == item.kind, gap: Self.rowSignGap, pull: pull(item, at: index, among: shown)) {
                // Under the pointer the sign fades into the handle, a small one,
                // in its own place (owner 2026-12-23).
                ZStack {
                    Image(systemName: item.symbol).opacity(grip == item.kind || held ? 0 : 1)
                    Image(Symbols.drag, bundle: Symbols.bundle).imageScale(.small)
                        .opacity(grip == item.kind || held ? 1 : 0)
                }
                .frame(width: Self.rowSign, height: Self.rowSign)
                Text(item.kind.title)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .frame(width: 104 + Self.rowSign + Self.rowSignGap)
            .popover(isPresented: Binding(
                get: { dressing == item.kind }, set: { if !$0 { dressing = nil } }
            ), arrowEdge: .bottom) {
                PropIconPicker(item: item) { dressing = nil }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dressing = item.kind }
            .onHover { over in
                withAnimation(.smooth(duration: Motion.Time.faster)) {
                    if over { grip = item.kind } else if grip == item.kind { grip = nil }
                }
            }
            // The sign and its name start on the title's words, their signs'
            // middles with the heading's.
            .padding(.leading, titleStep - (Self.rowSign - Self.sign) / 2)
            value(item.kind)
            Spacer(minLength: 0)
        }
        .frame(height: TaskProps.row)
        .offset(y: held ? carry?.offset(at: index, step: TaskProps.row) ?? 0 : 0)
        .zIndex(held ? 1 : 0)
    }
}

/// The same properties in the settings: what shows, in what order, under
/// what sign.
struct PropsSettings: View {
    let row: CGFloat
    let tint: Color
    @ObservedObject private var layout = PropsLayout.shared
    @State private var carry: RowCarry?
    @State private var dressing: PropKind?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(layout.items.enumerated()), id: \.element.kind) { index, item in
                line(item, at: index)
            }
        }
        .font(.system(size: 13))
    }

    private func line(_ item: PropItem, at index: Int) -> some View {
        let held = carry?.kind == item.kind
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .frame(width: 20, height: row)
                .overlay(PullArea(
                    pull: { way in
                        var now = carry ?? RowCarry(kind: item.kind, from: index, way: 0)
                        now.pull(way, step: row, among: layout.items.map(\.kind))
                        carry = now
                    },
                    end: { withAnimation(.smooth(duration: Motion.Time.normal)) { carry = nil } }
                ))
            Button { dressing = item.kind } label: {
                PropertyCell(inset: 0, height: 26, lit: dressing == item.kind) {
                    Image(systemName: item.symbol).frame(width: 26)
                }
            }
            .buttonStyle(.plain)
            .help(L10n.Props.icon)
            .popover(isPresented: Binding(
                get: { dressing == item.kind }, set: { if !$0 { dressing = nil } }
            ), arrowEdge: .bottom) {
                PropIconPicker(item: item) { dressing = nil }
            }
            Text(item.kind.title)
            Spacer(minLength: 8)
            Toggle(item.kind.title, isOn: Binding(
                get: { !item.hidden }, set: { on in layout.edit(item.kind) { $0.hidden = !on } }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(tint)
        }
        .padding(.horizontal, 12)
        .frame(height: row)
        .overlay(alignment: .top) {
            if index > 0 { SettingsRule() }
        }
        .offset(y: held ? carry?.offset(at: index, step: row) ?? 0 : 0)
        .zIndex(held ? 1 : 0)
    }
}

/// A value of a property: plain words that light up under the pointer. Every
/// value starts at the same `x`, whatever it does on a click.
struct PropertyCell<Content: View>: View {
    var inset: CGFloat = 6
    var height: CGFloat = 22
    var lit = false
    var gap: CGFloat = 6
    var pull: PullArea?
    @ViewBuilder let content: Content
    @State private var hovered = false

    /// A squarish plate, under the pointer only (owner 2026-12-22).
    private var fill: Color {
        hovered || lit ? Color(nsColor: .labelColor).opacity(0.08) : .clear
    }

    var body: some View {
        HStack(spacing: gap) { content }
            .padding(.horizontal, inset)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
            .contentShape(Rectangle())
            .overlay { pull }
            .onHover { over in
                withAnimation(.smooth(duration: Motion.Time.faster)) { hovered = over }
            }
    }
}

// CUSTOM-VIEW: takes a click and a pull itself, also as the first click on a
// window behind; no AppKit control does both.
struct PullArea: NSViewRepresentable {
    var click: () -> Void = {}
    /// How far down from where it was pressed.
    let pull: (CGFloat) -> Void
    let end: () -> Void

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.area = self }

    final class Area: NSView {
        fileprivate var area: PullArea?
        private var start: CGFloat?
        private var pulling = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow.y
            pulling = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let way = start - event.locationInWindow.y
            if !pulling, abs(way) < 4 { return }
            pulling = true
            area?.pull(way)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            if pulling { area?.end() } else { area?.click() }
            pulling = false
        }
    }
}

/// A cell that copies on a click; the sign shows under the pointer only.
private struct CopyCell<Content: View>: View {
    let text: String
    @ViewBuilder let content: Content
    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        Button {
            Clipboard.board.clearContents()
            Clipboard.board.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            PropertyCell {
                content
                SwapIcon(symbol: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
                    .foregroundStyle(.secondary)
                    .opacity(hovered || copied ? 1 : 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Common.copy)
        .onHover { over in
            withAnimation(.smooth(duration: Motion.Time.faster)) { hovered = over }
        }
    }
}

private extension View {
    /// A menu without the system's own inset and chevron.
    func propertyMenu() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

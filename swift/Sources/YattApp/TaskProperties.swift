import AppKit
import SwiftUI
import YattFFIBindings
import YattUI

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

    var height: CGFloat { CGFloat(3 + (parent == nil ? 0 : 1) + (created == nil ? 0 : 1)) * Self.row + Self.lead + 2 }
    /// The air between the title and the first property.
    static let lead: CGFloat = 18
    static let row: CGFloat = 26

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

struct TaskPropsView: View {
    let props: TaskProps
    let move: (ColumnId) -> Void
    let setDue: (Date?) -> Void
    let openParent: (String) -> Void
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("square.split.2x1", L10n.Props.column) {
                Menu {
                    ForEach(props.columns, id: \.id) { column in
                        Button(column.name) { move(column.id) }
                    }
                } label: {
                    PropertyCell { Text(props.column) }
                }
                .propertyMenu()
            }
            if let parent = props.parent {
                row("arrow.turn.left.up", L10n.Props.parent) {
                    Button { openParent(parent.taskId) } label: {
                        PropertyCell {
                            Text(parent.title.isEmpty ? L10n.Props.untitled : parent.title).underline()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            row("calendar", L10n.Props.due) {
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
            row("clock", L10n.Props.time) {
                // The whole value is the copy button, as a Notion cell is.
                CopyCell(text: props.copy) {
                    Text(props.time).monospacedDigit()
                    if let note = props.timeNote {
                        Text(note).foregroundStyle(.tertiary).help(note)
                    }
                }
            }
            if let created = props.created {
                row("plus.circle", L10n.Props.created) {
                    PropertyCell { Text(created) }
                }
            }
        }
        .font(.system(size: Typography.taskSize))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setDue(in days: Int) {
        setDue(Calendar.current.date(byAdding: .day, value: days, to: Date()))
    }

    private func row(_ symbol: String, _ name: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 8) {
            // The sign stands in the checkbox's column, the name starts where
            // the subtasks' words do.
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16, height: 16)
                Text(name)
            }
            .foregroundStyle(.tertiary)
            .frame(width: 120, alignment: .leading)
            value()
            Spacer(minLength: 0)
        }
        .frame(height: TaskProps.row)
    }
}

/// A value of a property: plain words that light up under the pointer. Every
/// value starts at the same `x`, whatever it does on a click.
struct PropertyCell<Content: View>: View {
    static var inset: CGFloat { 8 }
    @ViewBuilder let content: Content
    @State private var hovered = false

    /// A link chip's fill, under the pointer only (owner 2026-12-19).
    private var fill: Color {
        hovered ? Color(nsColor: .labelColor).opacity(0.08) : .clear
    }

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.horizontal, Self.inset)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(fill))
            .contentShape(Rectangle())
            .onHover { over in
                withAnimation(.smooth(duration: Motion.Time.faster)) { hovered = over }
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
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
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

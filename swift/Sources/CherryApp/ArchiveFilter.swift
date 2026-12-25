import AppKit
import CherryUI

/// What of the archive is shown (owner 2026-12-23): the spaces picked, the
/// done or the rest, and only the tasks with a note.
struct ArchiveFilter: Equatable {
    /// None picked: every space.
    var spaces: Set<String> = []
    var done: Bool?
    var noted = false

    var isOn: Bool { self != ArchiveFilter() }

    func passes(_ entry: NoteEntry) -> Bool {
        (spaces.isEmpty || spaces.contains(entry.spaceId))
            && (done == nil || done == entry.done)
            && (!noted || entry.noted)
    }
}

/// The archive's filter button: the bar's own round glass with the system's
/// menu. Its sign takes the accent while something is filtered out.
/// DESIGN-TODO: no mock in Sketch.
@MainActor
final class ArchiveFilterButton: NSObject {
    let view: GlassButton
    var spaces: () -> [(id: String, name: String)] = { [] }
    var onChange: (() -> Void)?
    private(set) var filter = ArchiveFilter()

    override init() {
        view = GlassButton(frame: .zero, glyphs: [Self.glyph(on: false)], style: .glass)
        super.init()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.toolTip = L10n.Archive.filter
        view.setAction { [weak self] in self?.open() }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
            view.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        dress()
    }

    private static func glyph(on: Bool) -> GlassButton.Glyph {
        .init(
            content: .symbol("line.3.horizontal.decrease"),
            size: Typography.toolbarPaneIconSize,
            color: on ? .controlAccentColor : Palette.headerGlyph,
            frame: CGRect(x: 10, y: 10, width: 16, height: 16)
        )
    }

    private func dress() {
        view.setGlyphs([Self.glyph(on: filter.isOn)])
        view.setAccessibilityLabel(L10n.Archive.filter)
        view.setAccessibilityValue(filter.isOn ? L10n.Archive.filterOn : nil)
    }

    private func change(_ edit: (inout ArchiveFilter) -> Void) {
        edit(&filter)
        dress()
        onChange?()
    }

    /// A space deleted meanwhile filters nothing.
    func keep(spaces: Set<String>) {
        guard !filter.spaces.isSubset(of: spaces) else { return }
        filter.spaces.formIntersection(spaces)
        dress()
    }

    private func open() {
        // Under the button, by its leading edge; the system turns it round
        // where the screen ends.
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 6 : -6), in: view)
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let spaces = spaces()
        if spaces.count > 1 {
            menu.addItem(.sectionHeader(title: L10n.Archive.spaces))
            for space in spaces {
                menu.addItem(item(space.name, on: filter.spaces.contains(space.id)) {
                    if $0.spaces.remove(space.id) == nil { $0.spaces.insert(space.id) }
                })
            }
        }
        menu.addItem(.sectionHeader(title: L10n.Archive.tasks))
        menu.addItem(item(L10n.Archive.open, on: filter.done == false) { $0.done = $0.done == false ? nil : false })
        menu.addItem(item(L10n.Archive.done, on: filter.done == true) { $0.done = $0.done == true ? nil : true })
        menu.addItem(item(L10n.Archive.noted, on: filter.noted) { $0.noted.toggle() })
        menu.addItem(.separator())
        let reset = item(L10n.Archive.reset, on: false) { $0 = ArchiveFilter() }
        reset.isEnabled = filter.isOn
        menu.addItem(reset)
        return menu
    }

    private func item(_ title: String, on: Bool, _ edit: @escaping (inout ArchiveFilter) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        item.representedObject = Edit(edit)
        return item
    }

    private final class Edit {
        let run: (inout ArchiveFilter) -> Void
        init(_ run: @escaping (inout ArchiveFilter) -> Void) { self.run = run }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let edit = sender.representedObject as? Edit { change(edit.run) }
    }
}

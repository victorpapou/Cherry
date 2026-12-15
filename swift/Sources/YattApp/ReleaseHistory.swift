import AppKit

/// The release history (owner request 2026-12-15): the help sheet's panel
/// one to one — a glass slab over the dimmed window, a scroll of releases
/// under the heading, one «Понятно» across the foot. The list comes from
/// GitHub Releases (owner 2026-12-15: the network, as the updater's).
@MainActor
final class ReleaseHistoryController: NSViewController {
    /// One release as GitHub tells it.
    struct Release: Decodable, Equatable {
        let name: String?
        let tagName: String
        let publishedAt: String?
        let body: String?

        enum CodingKeys: String, CodingKey {
            case name
            case tagName = "tag_name"
            case publishedAt = "published_at"
            case body
        }
    }

    private enum Metrics {
        static let width: CGFloat = 420
        /// The clear room around the plate: its shadow must not meet the
        /// window's edge (it was cut there into stray corners).
        static let room: CGFloat = 48
        static let scrollHeight: CGFloat = 580
        /// The list's soft edge under the button.
        static let footFade: CGFloat = 88
        /// The app icon's picture has this much clear room around its tile.
        static let iconClear: CGFloat = 3
        static let gap: CGFloat = 16
        static let icon: CGFloat = 32
        static let radius: CGFloat = 32
        static let buttonHeight: CGFloat = 32
        static let buttonMargin: CGFloat = HelpSheetController.stripeInset
        static let rowPadX: CGFloat = 30
        /// Between releases; between a release's lines less.
        static let releaseGap: CGFloat = 22
        static let lineGap: CGFloat = 5
    }

    private static let feed = URL(
        string: "https://api.github.com/repos/victorpapou/yatt/releases?per_page=25"
    )!

    /// The last good answer: an opening with no network still shows the
    /// history that was.
    private static var cache: [Release]?

    /// «15 декабря 2026» out of the ISO date GitHub sends.
    static func date(of iso: String?) -> String {
        guard let iso,
              let day = ISO8601DateFormatter().date(from: iso) else { return "" }
        let told = DateFormatter()
        told.locale = Locale(identifier: "ru_RU")
        told.dateFormat = "d MMMM yyyy"
        return told.string(from: day)
    }

    /// The release's own name, and the tag as the fallback.
    static func title(of release: Release) -> String {
        let told = release.name?.isEmpty == false
            ? release.name!
            : release.tagName
        return told.hasPrefix("v") ? String(told.dropFirst()) : told
    }

    /// The notes as they were written: blank edges and the markdown's
    /// emphasis marks off, the lines kept.
    static func notes(of release: Release) -> String {
        guard var body = release.body, !body.isEmpty else { return "" }
        body = body
            .split(separator: "\n", omittingEmptySubsequences: true)
            .joined(separator: "\n")
        return body
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The lines of the whole history: a heading, a date, the notes, and a
    /// breath between the releases. Empty releases take no room.
    static func lines(of releases: [Release]) -> [(heading: String, date: String, notes: String)] {
        releases.map { release in
            (
                title(of: release),
                date(of: release.publishedAt),
                notes(of: release)
            )
        }
    }

    /// The window the panel lies over; nil when not shown.
    private weak var host: NSWindow?
    private var scrim: Scrim?
    private let stack = NSStackView()
    private var loaded = false

    static func isShown(over window: NSWindow) -> Bool {
        window.childWindows?.contains { $0 is PanelWindow } == true
    }

    /// The panel over the window, as the help sheet shows its own.
    func present(over parent: NSWindow) {
        guard !Self.isShown(over: parent), let frameView = parent.contentView?.superview else { return }
        let window = PanelWindow(contentViewController: self)
        window.title = "История релизов"
        window.styleMask = [.borderless]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        host = parent
        let scrim = Scrim(frame: frameView.bounds)
        scrim.autoresizingMask = [.width, .height]
        scrim.onClick = { [weak self] in self?.close() }
        scrim.alphaValue = 0
        frameView.addSubview(scrim)
        self.scrim = scrim
        window.setFrameOrigin(NSPoint(
            x: parent.frame.midX - window.frame.width / 2,
            y: parent.frame.midY - window.frame.height / 2
        ))
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostResized),
            name: NSWindow.didResizeNotification, object: parent
        )
        pose(0)
        parent.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        Glide.alpha(scrim, to: 1)
        Glide.value(self, "shown", from: 0, to: 1, law: Motion.normal.bouncy2, apply: { [weak self] in
            self?.pose($0)
        })
        load()
    }

    @objc private func hostResized() {
        guard let host, let window = view.window else { return }
        window.setFrameOrigin(NSPoint(
            x: host.frame.midX - window.frame.width / 2,
            y: host.frame.midY - window.frame.height / 2
        ))
    }

    @objc func close() {
        guard let panel = view.window, let parent = host else { return }
        host = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: parent)
        parent.makeKeyAndOrderFront(nil)
        // It goes the way it came, quicker and without the bounce.
        panel.ignoresMouseEvents = true
        Glide.value(self, "shown", from: 1, to: 0, law: Motion.faster.eased, apply: { [self] in
            pose($0)
        }, done: {
            parent.removeChildWindow(panel)
            panel.orderOut(nil)
        })
        if let scrim {
            self.scrim = nil
            // It lets go of the clicks at once and fades on its own.
            scrim.passes = true
            Glide.alpha(scrim, to: 0) { scrim.removeFromSuperview() }
        }
    }

    /// 0 is away, 1 in place: it grows the last few percent and settles, as
    /// the system's alerts do.
    private func pose(_ shown: CGFloat) {
        guard let panel = view.window, let layer = plate.layer else { return }
        let scale = 0.9 + 0.1 * shown
        let size = plate.bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The layer hangs by its corner: keep the middle where it is.
        layer.setAffineTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: size.width * (1 - scale) / 2, ty: size.height * (1 - scale) / 2 - 8 * (1 - shown)
        ))
        CATransaction.commit()
        panel.alphaValue = min(max(shown * 1.6, 0), 1)
    }

    /// The plate with everything on it; `view` is the clear room around it.
    private(set) var plate = NSView()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.scrollHeight))

        let title = NSTextField(labelWithString: "История релизов")
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(
            top: 0, left: Metrics.rowPadX, bottom: Metrics.footFade, right: Metrics.rowPadX
        )
        stack.spacing = Metrics.releaseGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        // «Загружаем…» stands until the feed answers; then the releases
        // arrive, or the word about the network (owner 2026-12-15).
        stack.addArrangedSubview(whisper("Загружаем историю…"))

        let scroll = SoftScrollView()
        scroll.fadeTop = 24
        scroll.fadeBottom = Metrics.footFade
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Metrics.footFade, right: 0)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        // The heading scrolls away with the list.
        document.addSubview(icon)
        document.addSubview(title)
        document.addSubview(stack)
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        let done = SheetButton(title: "Понятно", target: self, action: #selector(close))
        done.isBordered = false
        done.font = .systemFont(ofSize: 13, weight: .semibold)
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(done)

        let cancel = NSButton(title: "", target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        cancel.isBordered = false // a bordered one shows a sliver even at 0×0
        cancel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.widthAnchor.constraint(equalToConstant: 0),
            cancel.heightAnchor.constraint(equalToConstant: 0),
        ])

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Metrics.rowPadX - Metrics.iconClear),
            icon.topAnchor.constraint(equalTo: document.topAnchor, constant: Metrics.rowPadX - Metrics.iconClear),
            icon.widthAnchor.constraint(equalToConstant: Metrics.icon),
            icon.heightAnchor.constraint(equalToConstant: Metrics.icon),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: Metrics.gap - 6),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Metrics.scrollHeight),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            done.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.buttonMargin),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.buttonMargin),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.buttonMargin),
            done.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])

        root.frame = NSRect(
            x: 0, y: 0, width: Metrics.width, height: Metrics.scrollHeight
        )

        let holder = Room(frame: root.frame.insetBy(dx: -Metrics.room, dy: -Metrics.room))
        holder.plate = root
        holder.onClickOutside = { [weak self] in self?.close() }
        holder.frame.origin = .zero
        root.setFrameOrigin(NSPoint(x: Metrics.room, y: Metrics.room))
        holder.wantsLayer = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: root.bounds)
            glass.cornerRadius = Metrics.radius
            glass.autoresizingMask = [.width, .height]
            let frost = Frost(frame: root.bounds)
            frost.autoresizingMask = [.width, .height]
            frost.radius = Metrics.radius
            root.addSubview(frost, positioned: .below, relativeTo: nil)
            root.addSubview(glass, positioned: .below, relativeTo: nil)
        }
        root.wantsLayer = true
        // The window casts none: the plate's own soft one, with room to fall.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        root.shadow = shadow
        holder.addSubview(root)
        plate = root
        view = holder
    }

    /// The list's blocks: a release takes a heading, a date and its notes;
    /// the network's word stands alone.
    private func whisper(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: Metrics.width - 2 * Metrics.rowPadX)
            .isActive = true
        return label
    }

    /// One release on the plate: its name, when it came, and what it says.
    private func block(_ line: (heading: String, date: String, notes: String)) -> NSView {
        let piece = NSStackView()
        piece.orientation = .vertical
        piece.alignment = .leading
        piece.spacing = Metrics.lineGap
        piece.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        let heading = NSTextField(labelWithString: line.heading)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor
        piece.addArrangedSubview(heading)

        if !line.date.isEmpty {
            let date = NSTextField(labelWithString: line.date)
            date.font = .systemFont(ofSize: 11)
            date.textColor = .secondaryLabelColor
            piece.addArrangedSubview(date)
        }

        if !line.notes.isEmpty {
            let notes = NSTextField(wrappingLabelWithString: line.notes)
            notes.font = .systemFont(ofSize: 13)
            notes.textColor = .labelColor
            notes.translatesAutoresizingMaskIntoConstraints = false
            notes.widthAnchor.constraint(lessThanOrEqualToConstant: Metrics.width - 2 * Metrics.rowPadX)
                .isActive = true
            piece.addArrangedSubview(notes)
        }
        return piece
    }

    /// The feed answers: the cached history first, the fresh one over it.
    private func load() {
        if let cache = Self.cache { fill(cache) }
        guard !loaded else { return }
        loaded = true
        Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: Self.feed)
                let releases = try JSONDecoder().decode([Release].self, from: data)
                Self.cache = releases
                self?.fill(releases)
            } catch {
                if Self.cache == nil {
                    self?.fill([])
                }
                self?.loaded = false
            }
        }
    }

    private func fill(_ releases: [Release]) {
        let lines = Self.lines(of: releases)
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        if lines.isEmpty {
            stack.addArrangedSubview(whisper(
                "Не удалось загрузить историю. Проверьте сеть и откройте ещё раз."
            ))
            return
        }
        for line in lines {
            stack.addArrangedSubview(block(line))
        }
    }
}

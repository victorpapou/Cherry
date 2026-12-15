import AppKit

/// «Что нового» (owner 2026-12-15): слой поверх окна настроек — плашка с
/// backdrop-blur (NSVisualEffectView `.withinWindow`: она живьём размывает
/// страницы под собой, без снимка и без своего стекла), без рамки и
/// затемнения, углы режет само окно. Список — с GitHub Releases
/// (owner 2026-12-15: сеть, как у обновлений).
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
        /// The header row stands clear of the traffic lights: one small
        /// native line, centred (owner 2026-12-15).
        static let headerTop: CGFloat = 14
        static let side: CGFloat = 24
        /// The releases breathe like the settings' islands.
        static let releaseGap: CGFloat = 22
        static let lineGap: CGFloat = 5
        /// The list's soft edges: the content melts towards the toolbar at
        /// the top (as the update overlay's does) and ends at the button at
        /// the foot (owner 2026-12-15).
        static let topFade: CGFloat = 44
        static let footFade: CGFloat = 64
        static let buttonHeight: CGFloat = 32
        static let buttonMargin: CGFloat = 20
        /// The scroll ends at the button's top edge, so the melt hugs it.
        static let listBottom: CGFloat = 52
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

    /// The lines of the whole history: a heading, a date, the notes. Empty
    /// releases take no room.
    static func lines(of releases: [Release]) -> [(heading: String, date: String, notes: String)] {
        releases.map { release in
            (
                title(of: release),
                date(of: release.publishedAt),
                notes(of: release)
            )
        }
    }

    /// The window the layer lies over; nil while away.
    private weak var host: NSWindow?
    private(set) var isShown = false
    private let stack = NSStackView()
    private var loaded = false

    /// The layer with everything on it.
    private(set) var plate = NSView()

    /// The layer over the window's content: a backdrop-blur plate — the
    /// pages blur live under it, no snapshot, no glass of its own
    /// (owner 2026-12-15).
    func present(over parent: NSWindow) {
        guard !isShown, let content = parent.contentView else { return }
        host = parent
        isShown = true
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view, positioned: .above, relativeTo: nil)
        pose(0)
        Glide.value(self, "shown", from: 0, to: 1, law: Motion.normal.eased, apply: { [weak self] in
            self?.pose($0)
        })
        load()
    }

    @objc func close() {
        guard isShown else { return }
        host = nil
        isShown = false
        // It goes the way it came, quicker and without the bounce.
        Glide.value(self, "shown", from: 1, to: 0, law: Motion.faster.eased, apply: { [self] in
            pose($0)
        }, done: { [weak self] in
            self?.view.removeFromSuperview()
        })
    }

    /// 0 is away, 1 in place: no sheet spring — the blur itself fades
    /// (owner 2026-12-15).
    private func pose(_ shown: CGFloat) {
        plate.alphaValue = min(max(shown, 0), 1)
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true

        // The backdrop-blur plate: it blurs the pages live where they stand
        // (owner 2026-12-15), the same material the window's own ground
        // wears, so the tone stays of a kind with it.
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(blur)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            blur.topAnchor.constraint(equalTo: root.topAnchor),
            blur.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let title = NSTextField(labelWithString: "Что нового")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])

        // One small native line: the icon and the title together, centred
        // over the list (owner 2026-12-15).
        let header = NSStackView(views: [icon, title])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(
            top: 0, left: Metrics.side, bottom: 0, right: Metrics.side
        )
        stack.spacing = Metrics.releaseGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        // «Загружаем…» stands until the feed answers; then the releases
        // arrive, or the word about the network (owner 2026-12-15).
        stack.addArrangedSubview(whisper("Загружаем историю…"))

        let scroll = SoftScrollView()
        scroll.fadeTop = Metrics.topFade
        scroll.fadeBottom = Metrics.footFade
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
            top: Metrics.topFade, left: 0, bottom: Metrics.footFade, right: 0
        )
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // The list runs the full height; the header stands over it, and the
        // content melts under the pair towards the toolbar.
        root.addSubview(scroll)
        root.addSubview(header)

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
            header.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.headerTop),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.listBottom),
            // The document is sized by the stack: the stack fills it, and
            // the document hangs by the clip's top (owner 2026-12-15; the
            // old outer bottom pin left the document zero-height, and the
            // first heading hid over the clip's edge).
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            done.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.buttonMargin),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.buttonMargin),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.buttonMargin),
            done.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])

        plate = root
        view = root
    }

    /// The list's blocks: a release takes a heading, a date and its notes;
    /// the network's word stands alone. All left-handed, as the list reads
    /// (owner 2026-12-15).
    private func whisper(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    /// One release on the layer: its name, when it came, and what it says.
    private func block(_ line: (heading: String, date: String, notes: String)) -> NSView {
        let piece = NSStackView()
        piece.orientation = .vertical
        piece.alignment = .leading
        piece.spacing = Metrics.lineGap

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
            notes.widthAnchor.constraint(lessThanOrEqualToConstant: 372)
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

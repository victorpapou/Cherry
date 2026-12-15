import AppKit
import CoreImage

/// «Что нового» (owner 2026-12-15): слой поверх окна настроек без стекла —
/// сами страницы уходят под блюр (снимок контента, CIGaussianBlur), а текст
/// лежит поверх прямо. Список — с GitHub Releases (owner 2026-12-15: сеть,
/// как у обновлений).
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
        /// The heading sits under the traffic lights, with the pages' air.
        static let top: CGFloat = 40
        static let side: CGFloat = 24
        /// The releases breathe like the settings' islands.
        static let releaseGap: CGFloat = 22
        static let lineGap: CGFloat = 5
        /// The list's soft edge under the button.
        static let footFade: CGFloat = 88
        static let buttonHeight: CGFloat = 32
        static let buttonMargin: CGFloat = 20
        /// The list ends over the button, not under it.
        static let listBottom: CGFloat = 72
        /// How much the pages melt under the layer (owner 2026-12-15: the
        /// headings stay readable, tune on sight).
        static let blur: CGFloat = 8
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
    /// The pages that stand melted under the layer; they come back on
    /// close.
    private weak var covered: NSView?
    private(set) var isShown = false
    private let stack = NSStackView()
    private var loaded = false

    /// The layer with everything on it.
    private(set) var plate = NSView()

    /// The pages' own picture, melted: the islands blur under the text
    /// (owner 2026-12-15). The snapshot keeps the pages' alpha — the
    /// window's own glass shows through, so the tone stays the live one. A
    /// whole-window snapshot was lighter: its vibrancy view renders flat
    /// offscreen, not as the desk shows it. The blur eats past the edges,
    /// so the picture is taken with room all around.
    private func meltedPages(of pages: NSView) -> NSImageView? {
        let margin: CGFloat = Metrics.blur
        let room = pages.bounds.insetBy(dx: -margin, dy: -margin)
        guard let rep = pages.bitmapImageRepForCachingDisplay(in: room) else { return nil }
        pages.cacheDisplay(in: room, to: rep)
        guard let taken = rep.cgImage else { return nil }
        let melted = CIImage(cgImage: taken)
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: Metrics.blur])
        let context = CIContext()
        guard let image = context.createCGImage(melted, from: CIImage(cgImage: taken).extent) else {
            return nil
        }
        let picture = NSImageView(image: NSImage(cgImage: image, size: room.size))
        picture.frame = room
        picture.autoresizingMask = [.width, .height]
        picture.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(picture)
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -margin),
            picture.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: margin),
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: -margin),
            picture.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: margin),
        ])
        return picture
    }

    /// The layer over the window's content: the islands blur under the text,
    /// no glass of its own (owner 2026-12-15). The crisp pages step away —
    /// only their melted copy stands over the window's own glass.
    func present(over parent: NSWindow, pages: NSView) {
        guard !isShown, let content = parent.contentView else { return }
        host = parent
        isShown = true
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        // The pages first, then the text: the layer has no ground of its own.
        let melted = meltedPages(of: pages)
        if let melted {
            view.addSubview(melted)
            // Only with a melt to show: otherwise the window would stand
            // empty.
            pages.isHidden = true
            covered = pages
        }
        content.addSubview(view, positioned: .above, relativeTo: nil)
        pose(0)
        Glide.value(self, "shown", from: 0, to: 1, law: Motion.normal.bouncy2, apply: { [weak self] in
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
            self?.covered?.isHidden = false
            self?.covered = nil
        })
    }

    /// 0 is away, 1 in place: it comes up a few points and settles, as the
    /// settings' own overlays do.
    private func pose(_ shown: CGFloat) {
        guard let layer = plate.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setAffineTransform(CGAffineTransform(
            translationX: 0, y: 16 * (1 - shown)
        ))
        CATransaction.commit()
        plate.alphaValue = min(max(shown * 1.6, 0), 1)
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true

        let title = NSTextField(labelWithString: "Что нового")
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false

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
        scroll.fadeTop = 24
        scroll.fadeBottom = Metrics.footFade
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
            top: 0, left: 0, bottom: Metrics.footFade, right: 0
        )
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // The heading stands on the layer; only the list rolls under it.
        root.addSubview(icon)
        root.addSubview(title)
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
            icon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.side),
            icon.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.top),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.listBottom),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
            done.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.buttonMargin),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.buttonMargin),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.buttonMargin),
            done.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])

        plate = root
        view = root
    }

    /// The list's blocks: a release takes a heading, a date and its notes;
    /// the network's word stands alone.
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

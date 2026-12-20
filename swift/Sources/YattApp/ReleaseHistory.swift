import AppKit
import YattUI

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
        /// The list breathes at the edges (owner 2026-12-17: … → 23 → 21 →
        /// 22).
        static let side: CGFloat = 22
        /// The notes' text width: the window minus the side padding; a bullet
        /// item's text yields the dot's column (8) plus the gap (12).
        static let notesWidth: CGFloat = 376
        static let itemTextWidth: CGFloat = 356
        /// The air between the list's items (owner 2026-12-17).
        static let itemGap: CGFloat = 10
        /// The air between a release's heading and its list (owner
        /// 2026-12-17).
        static let headGap: CGFloat = 18
        /// The bullet dots: the board's tree dots' size (owner 2026-12-17),
        /// in an 8pt column; the text yields the column plus the gap.
        static let bulletDotSize: CGFloat = 4
        static let bulletColumn: CGFloat = 8
        static let bulletGap: CGFloat = 12
        /// The releases breathe like the settings' islands (owner
        /// 2026-12-17: wider gaps between the entries).
        static let releaseGap: CGFloat = 40
        static let lineGap: CGFloat = 6
        /// The list's soft edges: the content melts towards the toolbar at
        /// the top (as the update overlay's does) and ends just above the
        /// button at the foot — the melt hugs it, without a dead zone
        /// between the list and the button (owner 2026-12-17: was 64 and
        /// stood as an empty band).
        /// The list's soft edges: the content melts towards the toolbar at
        /// the top (as the update overlay's does). The top melt keeps its
        /// smear of 40 but starts under the header, not at the very edge
        /// (owner 2026-12-17); the foot's melt sits tight on the button
        /// (owner 2026-12-17).
        static let topFade: CGFloat = 40
        static let topFadeOffset: CGFloat = 32
        static let footFade: CGFloat = 16
        static let buttonHeight: CGFloat = 32
        static let buttonMargin: CGFloat = 20
        /// The scroll ends at the button's top edge, so the melt hugs it.
        static let listBottom: CGFloat = 52
        /// The button's scale when the pop starts (owner 2026-12-17); the
        /// bouncy spring carries it past full and settles.
        static let popFrom: CGFloat = 0.6
        /// The loading column (owner 2026-12-17): the gap under the spinner
        /// and the column's lift off the plate's centre.
        static let snippetGap: CGFloat = 12
        static let snippetLift: CGFloat = 12
    }

    private static let feed = URL(
        string: "https://api.github.com/repos/victorpapou/Cherry/releases?per_page=25"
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

    /// The version alone: the release names begin with «Yatt», and the chip
    /// doesn't repeat it (owner 2026-12-17).
    static func versionOnly(_ title: String) -> String {
        title.hasPrefix("Cherry ") ? String(title.dropFirst("Cherry ".count)) : title.hasPrefix("Yatt ") ? String(title.dropFirst("Yatt ".count)) : title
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
    /// The release list reads from the top: a flipped document view, or the
    /// scroll keeps it pinned to the visible bottom at rest (owner
    /// 2026-12-16 — the hidden first heading of the older builds).
    private final class FlippedStack: NSStackView {
        override var isFlipped: Bool { true }
    }

    private let stack = FlippedStack()
    private var loaded = false
    /// The «Понятно» button, for its pop when the layer appears.
    private(set) weak var doneButton: NSButton?
    /// The loading state's views; gone once the feed has answered.
    private weak var loadingSpinner: NSProgressIndicator?
    private weak var loadingPlate: NSView?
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
        // The button pops in with a bounce while the plate fades (owner
        // 2026-12-17; fast speed, moderate bounce).
        Glide.value(self, "pop", from: Metrics.popFrom, to: 1, law: Motion.fast.bouncy2, apply: { [weak self] in
            self?.pop($0)
        })
        load()
    }

    /// Scales the button about its centre: the layer's anchor moves to the
    /// middle once, with the position compensated, so the pop grows inward.
    private func pop(_ scale: CGFloat) {
        guard let button = doneButton, let layer = button.layer else { return }
        if layer.anchorPoint.x != 0.5 {
            let size = button.bounds.size
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: layer.position.x + size.width / 2,
                                     y: layer.position.y + size.height / 2)
        }
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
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

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(
            // The first release clears the top melt (offset + smear): at
            // rest it reads whole, on the way up it melts under the header
            // (owner 2026-12-17).
            top: Metrics.topFadeOffset + Metrics.topFade, left: Metrics.side,
            bottom: 0, right: Metrics.side
        )
        stack.spacing = Metrics.releaseGap
        stack.translatesAutoresizingMaskIntoConstraints = false

        // The loading placeholder stands until the feed answers (owner
        // 2026-12-17); then the releases arrive, or the word about the
        // network (owner 2026-12-15).
        showLoading(in: root)

        let scroll = SoftScrollView()
        scroll.fadeTop = Metrics.topFade
        scroll.fadeTopOffset = Metrics.topFadeOffset
        scroll.fadeBottom = Metrics.footFade
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
            // The top fades by the stack's own inset; the foot's inset
            // keeps the last release reachable past the melt.
            top: 0, left: 0, bottom: Metrics.footFade, right: 0
        )
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // The stack is the document itself: no wrapper in between — the old
        // one collapsed to zero height and pushed the list down the window
        // (owner 2026-12-16).
        scroll.documentView = stack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // The list runs the full height; the header stands over it, and the
        // content melts under it towards the toolbar.
        root.addSubview(scroll)

        let done = SheetButton(title: L10n.Common.ok, target: self, action: #selector(close))
        done.isBordered = false
        done.font = .systemFont(ofSize: 13, weight: .semibold)
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
        done.wantsLayer = true
        doneButton = done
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
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.listBottom),
            // The document (the stack itself) hangs by the clip's top and
            // takes the clip's width; its height is the releases' own. The
            // top pin yields to scrolling (priority 250): at required every
            // relayout re-pinned the document to the clip and the list
            // jumped — it broke on a click inside a scrolled list (owner
            // 2026-12-17).
            {
                let top = stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
                top.priority = NSLayoutConstraint.Priority(250)
                return top
            }(),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            done.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.buttonMargin),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.buttonMargin),
            done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.buttonMargin),
            done.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])

        plate = root
        view = root
    }

    /// The list's blocks: a release takes a heading, a date and its notes; the
    /// network's word stands alone. All left-handed, as the list reads
    /// (owner 2026-12-15).
    private func whisper(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = false
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    /// One release on the layer: the date first, then the release in the
    /// chip (owner 2026-12-17: наоборот — дата и следом версия в бейдже), and
    /// the notes with line air, bullets hanging like real list items.
    private func block(_ line: (heading: String, date: String, notes: String)) -> NSView {
        let piece = NSStackView()
        piece.orientation = .vertical
        piece.alignment = .leading
        piece.spacing = Metrics.lineGap

        let headRow = NSStackView()
        headRow.orientation = .horizontal
        headRow.alignment = .centerY
        headRow.spacing = 8
        if !line.date.isEmpty {
            let date = NSTextField(labelWithString: line.date)
            date.font = .systemFont(ofSize: 14)
            date.textColor = .secondaryLabelColor
            headRow.addArrangedSubview(date)
        }
        headRow.addArrangedSubview(chip(Self.versionOnly(line.heading)))
        piece.addArrangedSubview(headRow)

        if !line.notes.isEmpty {
            // A real list (owner 2026-12-17): every bullet is a row of its
            // own — the dot, then the text by it — so a wrapped line aligns
            // under the text, the way an `li` does.
            let rows = NSStackView()
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = Metrics.itemGap
            for raw in line.notes.split(separator: "\n", omittingEmptySubsequences: true) {
                let text = String(raw)
                if text.hasPrefix("• ") || text.hasPrefix("- ") {
                    let row = NSStackView(views: [
                        DotView(frame: .zero),
                        noteLabel(String(text.dropFirst(2)), width: Metrics.itemTextWidth),
                    ])
                    row.orientation = .horizontal
                    row.alignment = .top
                    row.spacing = Metrics.bulletGap
                    rows.addArrangedSubview(row)
                } else {
                    rows.addArrangedSubview(noteLabel(text, width: Metrics.notesWidth))
                }
            }
            piece.addArrangedSubview(rows)
            // Air under the date row, so it doesn't press on the notes
            // (owner 2026-12-17: wider — 18).
            piece.setCustomSpacing(Metrics.headGap, after: headRow)
        }
        return piece
    }

    /// One notes paragraph: 13pt with line air, capped at the list's width.
    /// Not selectable: a click used to bring the field editor in, and it
    /// redrew the line without its line air — the list broke under the
    /// cursor (owner 2026-12-17).
    private func noteLabel(_ text: String, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = false
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ])
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    /// The release chip: the settings' DEV chip one to one (owner
    /// 2026-12-17) — caption type, whisper fill, capsule, no border.
    // CUSTOM-VIEW: AppKit has no chip control; only a filled capsule.
    private final class ChipView: NSView {
        let label: NSTextField
        init(_ text: String) {
            label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 9, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            ])
        }
        required init?(coder: NSCoder) { fatalError("no coder") }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            // A capsule: the radius is half the height, continuous corners.
            NSBezierPath.smooth(bounds, radius: bounds.height / 2).fill()
        }
    }

    private func chip(_ text: String) -> NSView { ChipView(text) }

    /// The bullet dot: the board's 4pt tree dot, dimmed, riding in an 8pt
    /// column; the circle sits on the first line's centre (owner 2026-12-17).
    // CUSTOM-VIEW: a 4pt dot has no native control; an ellipse, as the
    // board's tree dots are drawn.
    private final class DotView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            translatesAutoresizingMaskIntoConstraints = false
        }
        required init?(coder: NSCoder) { fatalError("no coder") }
        // The size must be said outright: a plain view has none, and the
        // stack crushes or stretches it (owner 2026-12-17, the jump hunt).
        override var intrinsicContentSize: NSSize {
            NSSize(width: Metrics.bulletColumn, height: 16)
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.setFill()
            // First line's centre, from the top; draw() counts from the foot.
            let y = bounds.height - 8 - Metrics.bulletDotSize / 2
            NSBezierPath(
                ovalIn: NSRect(x: (bounds.width - Metrics.bulletDotSize) / 2,
                               y: y,
                               width: Metrics.bulletDotSize,
                               height: Metrics.bulletDotSize)
            ).fill()
        }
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

    /// The loading state (owner 2026-12-17): the native spinner over the
    /// dimmed «Грузим обновления», centred on the plate.
    private func showLoading(in root: NSView) {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimation(nil)
        loadingSpinner = spinner

        let column = NSStackView(views: [spinner, whisper(L10n.History.loading)])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = Metrics.snippetGap
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        loadingPlate = column
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -Metrics.snippetLift),
        ])
    }

    /// Takes the loading state away once the feed has answered.
    private func hideLoading() {
        loadingSpinner?.stopAnimation(nil)
        loadingSpinner = nil
        loadingPlate?.removeFromSuperview()
        loadingPlate = nil
    }

    private func fill(_ releases: [Release]) {
        hideLoading()
        let lines = Self.lines(of: releases)
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        if lines.isEmpty {
            stack.addArrangedSubview(whisper(
                L10n.History.failed
            ))
            return
        }
        for line in lines {
            stack.addArrangedSubview(block(line))
        }
    }
}

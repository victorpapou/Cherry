import AppKit
import CherryUI

/// Links in the page body stand as chips (owner 2026-12-17): one short plate
/// on one line, not the whole address. The stored text stays the plain
/// address.
@MainActor
enum PageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let limit = 32
    /// A longer name melts away inside the chip (owner 2026-12-24).
    static let textWidth: CGFloat = 220
    private static let fade: CGFloat = 32
    /// Solid to clear, eased: no line where the fade begins or ends.
    private static var melt: NSGradient? {
        let steps = (0...8).map { CGFloat($0) / 8 }
        var at = steps
        return NSGradient(
            colors: steps.map { NSColor.black.withAlphaComponent(1 - $0 * $0 * (3 - 2 * $0)) },
            atLocations: &at, colorSpace: .deviceRGB
        )
    }
    /// The chip is a capsule of this height, the icon almost filling it.
    static let height: CGFloat = 24

    /// The chip in the text: the site's icon and the page's name (the short
    /// address until they arrive); `drawBackground` paints the plate under
    /// it, so it can answer to hover and the window.
    final class Attachment: NSTextAttachment {
        let source: String
        let url: URL
        /// The words of a `[words](address)` link; `nil` for a bare address.
        let name: String?
        /// What it was drawn with: a later answer means a new chip.
        let meta: LinkMeta.Page?

        @MainActor
        init(source: String, url: URL, name: String? = nil) {
            self.source = source
            self.url = url
            self.name = name
            let meta = LinkMeta.page(url)
            self.meta = meta
            super.init(data: nil, ofType: nil)
            // A point under the text around it, on the same baseline.
            let line = NSFont.systemFont(ofSize: Typography.taskSize)
            let font = NSFont.systemFont(ofSize: Typography.taskSize - 1, weight: .regular)
            let label = (name ?? PageLinks.label(url, title: meta?.title)) as NSString
            let favicon = meta?.icon ?? LinkMeta.siteIcon(url)
            let icon: CGFloat = 16, gap: CGFloat = 5, trail: CGFloat = 11
            let lead = (PageLinks.height - icon) / 2 + 2
            let full = ceil(label.size(withAttributes: [.font: font]).width)
            let text = min(full, PageLinks.textWidth)
            // No taller than the letters' own room, or the line grows; the
            // plate around it is drawn apart, at `PageLinks.height`.
            let size = NSSize(width: lead + icon + gap + text + trail, height: icon)
            image = NSImage(size: size, flipped: false) { rect in
                MainActor.assumeIsolated {
                    let box = NSRect(x: lead, y: (rect.height - icon) / 2, width: icon, height: icon)
                    if let favicon {
                        NSGraphicsContext.saveGraphicsState()
                        // Fitted, never cut: only a full square loses
                        // its sharp corners.
                        let scale = min(box.width / max(favicon.size.width, 1), box.height / max(favicon.size.height, 1))
                        let fit = NSSize(width: favicon.size.width * scale, height: favicon.size.height * scale)
                        let spot = NSRect(x: box.midX - fit.width / 2, y: box.midY - fit.height / 2, width: fit.width, height: fit.height)
                        NSBezierPath.smooth(spot, radius: 4).addClip()
                        favicon.draw(in: spot)
                        NSGraphicsContext.restoreGraphicsState()
                    } else if let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)
                            .applying(.init(paletteColors: [.secondaryLabelColor])))
                    {
                        symbol.draw(in: NSRect(
                            x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2,
                            width: symbol.size.width, height: symbol.size.height
                        ))
                    }
                    // No smoothing: with it regular reads as medium, as in
                    // `CenteredTextLayoutFragment`.
                    guard let context = NSGraphicsContext.current?.cgContext else { return }
                    context.setShouldSmoothFonts(false)
                    // Only the words melt: a layer of their own, cut to their room.
                    context.saveGState()
                    let room = NSRect(x: lead + icon + gap, y: 0, width: text, height: rect.height)
                    context.clip(to: room)
                    context.beginTransparencyLayer(auxiliaryInfo: nil)
                    defer {
                        if full > text {
                            context.setBlendMode(.destinationIn)
                            PageLinks.melt?.draw(
                                from: NSPoint(x: room.maxX - PageLinks.fade, y: 0), to: NSPoint(x: room.maxX, y: 0),
                                options: [.drawsBeforeStartingLocation]
                            )
                        }
                        context.endTransparencyLayer()
                        context.restoreGState()
                    }
                    label.draw(
                        at: NSPoint(x: lead + icon + gap, y: (rect.height - font.capHeight) / 2 + font.descender + 0.5),
                        withAttributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
                    )
                }
                return true
            }
            bounds = CGRect(x: 0, y: (line.capHeight - size.height) / 2, width: size.width, height: size.height)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }

    /// The page's name, or the address without its scheme, cut to fit.
    static func label(_ url: URL, title: String?) -> String {
        var name = tidy(title ?? "", url)
        if name.isEmpty {
            name = url.absoluteString
            for prefix in ["https://", "http://", "mailto:", "www."] where name.hasPrefix(prefix) {
                name.removeFirst(prefix.count)
            }
            if name.hasSuffix("/") { name.removeLast() }
            name = name.removingPercentEncoding ?? name
        }
        return name
    }

    static func short(_ name: String) -> String {
        name.count > limit ? name.prefix(limit - 1) + "…" : name
    }

    /// The first line of the title (X puts likes and replies under it),
    /// without the site's own name after it: the logo already says it.
    static func tidy(_ title: String, _ url: URL) -> String {
        let line = title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var name = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let host = (url.host ?? "").lowercased().split(separator: ".")
        for mark in [" | ", " - ", " · ", " — ", " – ", " / "] {
            guard let cut = name.range(of: mark, options: .backwards), cut.lowerBound > name.startIndex,
                  host.contains(Substring(name[cut.upperBound...].lowercased()))
            else { continue }
            name = String(name[..<cut.lowerBound])
        }
        return name
    }

    /// Redraws the chips whose page has answered since they were made. The
    /// text keeps its length, so the caret stays.
    static func refresh(_ storage: NSTextStorage, attributes: [NSAttributedString.Key: Any]) {
        var stale: [(NSRange, Attachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let chip = value as? Attachment, chip.meta == nil, LinkMeta.page(chip.url) != nil {
                stale.append((range, chip))
            }
        }
        for (range, chip) in stale {
            let fresh = NSMutableAttributedString(attachment: Attachment(source: chip.source, url: chip.url, name: chip.name))
            fresh.addAttributes(attributes, range: NSRange(location: 0, length: fresh.length))
            if let spans = storage.attribute(PageMarks.key, at: range.location, effectiveRange: nil) {
                fresh.addAttribute(PageMarks.key, value: spans, range: NSRange(location: 0, length: fresh.length))
            }
            storage.replaceCharacters(in: range, with: fresh)
        }
    }

    static func find(in text: String) -> [(range: NSRange, url: URL)] {
        let all = NSRange(location: 0, length: (text as NSString).length)
        return (detector?.matches(in: text, range: all) ?? []).compactMap { match in
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
            else { return nil }
            return (match.range, url)
        }
    }

    /// Turns finished addresses into chips. One still under the caret waits
    /// for a space or Return, unless `all` (load, paste, leaving the editor).
    /// Returns where the caret goes.
    @discardableResult
    static func form(
        _ storage: NSMutableAttributedString, attributes: [NSAttributedString.Key: Any],
        caret: Int, all: Bool
    ) -> Int {
        let text = storage.string as NSString
        var caret = caret
        for link in find(in: storage.string).reversed() {
            let end = NSMaxRange(link.range)
            let closed = end < text.length
                && CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: end)) ?? "a")
            guard all || closed else { continue }
            let spans = storage.attribute(PageMarks.key, at: link.range.location, effectiveRange: nil)
                as? [PageMarks.Span] ?? []
            // Code keeps its letters.
            if spans.contains(where: { $0.kind == .code }) { continue }
            let chip = NSMutableAttributedString(
                attachment: Attachment(source: text.substring(with: link.range), url: link.url)
            )
            chip.addAttributes(attributes, range: NSRange(location: 0, length: chip.length))
            if !spans.isEmpty { chip.addAttribute(PageMarks.key, value: spans, range: NSRange(location: 0, length: chip.length)) }
            storage.replaceCharacters(in: link.range, with: chip)
            if caret >= end {
                caret -= link.range.length - 1
            } else if caret > link.range.location {
                caret = link.range.location + 1
            }
        }
        return caret
    }

    /// The text with every chip spelled out again.
    static func plain(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: text.length), options: .reverse
        ) { value, range, _ in
            if let chip = value as? Attachment {
                result.replaceCharacters(in: range, with: chip.source)
            }
        }
        return result
    }

    static func chips(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
        var found: [(NSRange, URL)] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let chip = value as? Attachment { found.append((range, chip.url)) }
        }
        return found
    }

    static func plates(_ view: NSTextView, _ range: NSRange) -> [NSRect] {
        // The chip is centred on the capitals, which `CenteredTextLayoutFragment`
        // sets 1 pt above the middle of the line.
        SoftSelection.rects(view, range).map {
            NSRect(
                x: $0.minX + 1.5, y: $0.minY + Typography.taskLineHeight / 2 - 1 - height / 2,
                width: $0.width - 3, height: height
            )
        }
    }

    /// The capsules under the chips of `view`.
    static func drawPlates(in view: NSTextView, hovered: NSRange?) {
        for link in view.textStorage.map(chips) ?? [] {
            fill(in: view.window, hovered: link.range == hovered).setFill()
            for plate in plates(view, link.range) {
                NSBezierPath.smooth(plate, radius: plate.height / 2).fill()
            }
        }
    }

    static func fill(in window: NSWindow?, hovered: Bool) -> NSColor {
        .labelColor.withAlphaComponent(hovered ? 0.13 : window?.isKeyWindow == false ? 0.05 : 0.08)
    }
}

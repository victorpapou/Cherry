import AppKit
import YattUI

/// Links in the page body stand as chips (owner 2026-12-17). The stored text
/// stays the plain address: the chip is only how it is drawn.
@MainActor
enum PageLinks {
    /// Room inside the chip, left and right of the letters.
    static let pad: CGFloat = 4

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func find(in text: String) -> [(range: NSRange, url: URL)] {
        let all = NSRange(location: 0, length: (text as NSString).length)
        return (detector?.matches(in: text, range: all) ?? []).compactMap { match in
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
            else { return nil }
            return (match.range, url)
        }
    }

    /// Colours the links and makes room for their chips. Runs inside
    /// `restyle`, after the kerns and colours were reset.
    static func style(_ storage: NSTextStorage) {
        let text = storage.string as NSString
        func widen(_ index: Int, by extra: CGFloat) {
            let old = storage.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat ?? 0
            storage.addAttribute(.kern, value: old + extra, range: NSRange(location: index, length: 1))
        }
        for link in find(in: storage.string) {
            storage.addAttribute(.foregroundColor, value: Palette.accent, range: link.range)
            if link.range.location > 0, text.character(at: link.range.location - 1) != 10 {
                widen(link.range.location - 1, by: pad)
            }
            widen(NSMaxRange(link.range) - 1, by: pad)
        }
    }

    /// The chip's plates: one a line when the address wraps.
    static func plates(_ view: NSTextView, _ range: NSRange) -> [NSRect] {
        SoftSelection.rects(view, range).map {
            NSRect(x: $0.minX + 1.5 - pad, y: $0.minY + 1, width: $0.width - 3 + pad, height: $0.height - 2)
        }
    }

    static func fill(in window: NSWindow?, hovered: Bool) -> NSColor {
        window?.isKeyWindow == false
            ? .labelColor.withAlphaComponent(hovered ? 0.12 : 0.07)
            : Palette.accent.withAlphaComponent(hovered ? 0.24 : 0.13)
    }
}

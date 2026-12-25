import AppKit
import CherryUI

/// Marks inside a line of the page: bold, italic, struck, underlined,
/// highlighted and code. A `[words](address)` link is the link chip. The page stores markdown;
/// the editor shows the words in their dress, without the signs.
///
/// Every span remembers the sign it was written with, so text that was not
/// edited is written back exactly as it was stored.
@MainActor
enum PageMarks {
    static let key = NSAttributedString.Key("cherry.marks")

    enum Kind { case bold, italic, strike, underline, highlight, code }

    /// One stretch of a mark. A class: two spans side by side stay two.
    final class Span: NSObject {
        let kind: Kind
        let open: String
        let close: String

        init(_ kind: Kind, _ open: String, _ close: String) {
            self.kind = kind
            self.open = open
            self.close = close
        }
    }

    private static let pairs: [(kind: Kind, open: String, close: String)] = [
        (.bold, "**", "**"), (.bold, "__", "__"), (.strike, "~~", "~~"), (.highlight, "==", "=="),
        (.underline, "<u>", "</u>"), (.italic, "*", "*"), (.italic, "_", "_"),
    ]

    // MARK: - Markdown to text

    static func shown(_ line: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        parse(Array(line), [], into: result, attributes: attributes)
        return result
    }

    /// Several lines, as a table's cell holds them.
    static func shownLines(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: attributes)) }
            result.append(shown(line, attributes: attributes))
        }
        PageLinks.form(result, attributes: attributes, caret: 0, all: true)
        return result
    }

    static func markdownLines(_ text: NSAttributedString) -> String {
        let text = PageLinks.plain(text)
        var start = 0
        return text.string.components(separatedBy: "\n").map { line in
            let length = line.utf16.count
            defer { start += length + 1 }
            return markdown(text.attributedSubstring(from: NSRange(location: start, length: length)))
        }.joined(separator: "\n")
    }

    private static func parse(
        _ text: [Character], _ spans: [Span], into result: NSMutableAttributedString,
        attributes: [NSAttributedString.Key: Any]
    ) {
        var plain = ""
        var at = 0
        func put(_ piece: String, _ spans: [Span]) {
            guard !piece.isEmpty else { return }
            var own = attributes
            if !spans.isEmpty { own[key] = spans }
            result.append(NSAttributedString(string: piece, attributes: own))
        }
        while at < text.count {
            if let length = address(text, at) {
                plain += String(text[at..<at + length])
                at += length
            } else if text[at] == "\\", at + 1 < text.count {
                plain += String(text[at...at + 1])
                at += 2
            } else if text[at] == "`", let end = close(text, "`", "`", from: at) {
                put(plain, spans)
                plain = ""
                put(String(text[at + 1..<end]), spans + [Span(.code, "`", "`")])
                at = end + 1
            } else if let link = link(text, at) {
                put(plain, spans)
                plain = ""
                let inner = NSMutableAttributedString()
                parse(Array(text[at + 1..<link.label]), [], into: inner, attributes: [:])
                let chip = NSMutableAttributedString(attachment: PageLinks.Attachment(
                    source: String(text[at..<link.end]), url: link.url, name: PageLinks.plain(inner).string
                ))
                var own = attributes
                if !spans.isEmpty { own[key] = spans }
                chip.addAttributes(own, range: NSRange(location: 0, length: chip.length))
                result.append(chip)
                at = link.end
            } else if let found = pair(text, at) {
                put(plain, spans)
                plain = ""
                parse(
                    Array(text[at + found.open.count..<found.end]), spans + [Span(found.kind, found.open, found.close)],
                    into: result, attributes: attributes
                )
                at = found.end + found.close.count
            } else {
                // A run of a sign that opens nothing stays whole.
                let sign = text[at]
                repeat {
                    plain.append(text[at])
                    at += 1
                } while "*_~=`".contains(sign) && at < text.count && text[at] == sign
            }
        }
        put(plain, spans)
    }

    private static func starts(_ text: [Character], _ at: Int, _ piece: String) -> Bool {
        at + piece.count <= text.count && zip(text[at...], piece).allSatisfy(==)
    }

    private static func word(_ text: [Character], _ at: Int) -> Bool {
        text.indices.contains(at) && (text[at].isLetter || text[at].isNumber)
    }

    /// Length of a bare address starting here: its signs are not marks.
    private static func address(_ text: [Character], _ at: Int) -> Int? {
        guard starts(text, at, "http://") || starts(text, at, "https://") else { return nil }
        var end = at
        while end < text.count, !text[end].isWhitespace, !"<>[]()`".contains(text[end]) { end += 1 }
        while end > at, "*_~=.,".contains(text[end - 1]) { end -= 1 }
        return end - at
    }

    /// Where the closing sign stands: words touch both signs from inside.
    private static func close(_ text: [Character], _ open: String, _ close: String, from: Int) -> Int? {
        let first = from + open.count
        guard starts(text, from, open), first < text.count, !text[first].isWhitespace else { return nil }
        let sign = open.first!
        // `*` and `_` alone do not open inside a word (`2*3`, `snake_case`).
        let strict = "*_".contains(sign)
        if strict, word(text, from - 1) { return nil }
        var at = first
        while at < text.count {
            if let length = address(text, at), length > 0 {
                at += length
                continue
            }
            if at > first, starts(text, at, close), !text[at - 1].isWhitespace {
                // In a longer run (`***`) the closing sign is the last one.
                var end = at
                if close.first == sign, sign != "`" {
                    while starts(text, end + 1, close) { end += 1 }
                }
                let after = end + close.count
                let doubled = close.count == 1 && strict && text[at - 1] == sign
                if !doubled, !(strict && word(text, after)) { return end }
                at = after
                continue
            }
            at += 1
        }
        return nil
    }

    private static func pair(_ text: [Character], _ at: Int) -> (kind: Kind, open: String, close: String, end: Int)? {
        for pair in pairs where starts(text, at, pair.open) {
            // A single sign is not the half of a double one.
            if pair.open.count == 1, at + 1 < text.count, text[at + 1] == text[at] { continue }
            if let end = close(text, pair.open, pair.close, from: at) { return (pair.kind, pair.open, pair.close, end) }
        }
        return nil
    }

    /// `[words](address)`; a picture (`![`) is not a link.
    private static func link(_ text: [Character], _ at: Int) -> (label: Int, end: Int, url: URL)? {
        guard text[at] == "[", at == 0 || text[at - 1] != "!" else { return nil }
        var label = at + 1
        while label < text.count, text[label] != "]", text[label] != "[" { label += 1 }
        guard label > at + 1, starts(text, label, "](") else { return nil }
        var end = label + 2
        var depth = 0
        while end < text.count, !text[end].isWhitespace {
            if text[end] == "(" { depth += 1 }
            if text[end] == ")" {
                if depth == 0 { break }
                depth -= 1
            }
            end += 1
        }
        guard end < text.count, text[end] == ")" else { return nil }
        let address = String(text[label + 2..<end])
        guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return (label, end + 1, url)
    }

    // MARK: - Text to markdown

    /// One line back as markdown. Spaces at the edges of a span stay outside
    /// its signs, or it would not read back.
    static func markdown(_ line: NSAttributedString) -> String {
        let line = PageLinks.plain(line)
        var runs: [(text: String, spans: [Span])] = []
        line.enumerateAttribute(key, in: NSRange(location: 0, length: line.length)) { value, range, _ in
            runs.append(((line.string as NSString).substring(with: range), value as? [Span] ?? []))
        }
        var out = ""
        var open: [Span] = []
        var space = ""
        for run in runs {
            let body = run.text.drop(while: \.isWhitespace)
            if body.isEmpty {
                space += run.text
                continue
            }
            var kept = 0
            while kept < min(open.count, run.spans.count), open[kept] === run.spans[kept] { kept += 1 }
            out += open[kept...].reversed().map(\.close).joined()
            out += space + run.text.prefix(run.text.count - body.count)
            out += run.spans[kept...].map(\.open).joined()
            open = run.spans
            var words = String(body)
            space = ""
            while let last = words.last, last.isWhitespace {
                space = String(last) + space
                words.removeLast()
            }
            out += words
        }
        return out + open.reversed().map(\.close).joined() + space
    }

    // MARK: - Typing

    /// The span whose closing sign has just been typed at the end of `head`
    /// (the line up to the caret): where it starts and what it becomes.
    static func typed(
        _ head: NSAttributedString, attributes: [NSAttributedString.Key: Any]
    ) -> (range: NSRange, shown: NSAttributedString)? {
        let text = head.string
        guard let last = text.last, "*_~=`>)".contains(last) else { return nil }
        var index = text.startIndex
        while index < text.endIndex {
            let tail = String(text[index...])
            let before = index == text.startIndex ? nil : text[text.index(before: index)]
            // `2*3*`: inside a word a single `*` or `_` opens nothing.
            if let first = tail.first, "*_~=`<[".contains(first), before != first,
               !("*_".contains(first) && (before?.isLetter == true || before?.isNumber == true))
            {
                let shown = shown(tail, attributes: attributes)
                // A named link has just been closed: it is the chip.
                if first == "[", tail.hasSuffix(")"), shown.length == 1,
                   shown.attribute(.attachment, at: 0, effectiveRange: nil) is PageLinks.Attachment
                {
                    return (NSRange(location: index.utf16Offset(in: text), length: tail.utf16.count), shown)
                }
                // The whole tail is one span.
                var whole = NSRange()
                if shown.length > 0, shown.string != tail,
                   let spans = shown.attribute(key, at: 0, effectiveRange: nil) as? [Span], let outer = spans.first,
                   tail.hasPrefix(outer.open), tail.hasSuffix(outer.close),
                   markdown(shown) == tail
                {
                    let same = (1..<shown.length).allSatisfy {
                        (shown.attribute(key, at: $0, effectiveRange: &whole) as? [Span])?.first === outer
                    }
                    let start = index.utf16Offset(in: text)
                    // Inside code the signs are just letters.
                    let held = head.attribute(key, at: start, effectiveRange: nil) as? [Span]
                    if same, held?.contains(where: { $0.kind == .code }) != true {
                        return (NSRange(location: start, length: tail.utf16.count), shown)
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// What is typed at `caret` carries the marks of the letter before it; a
    /// code span ends with its last letter.
    static func typing(_ text: NSAttributedString, at caret: Int) -> [Span] {
        guard caret > 0, caret <= text.length, (text.string as NSString).character(at: caret - 1) != 10,
              let before = text.attribute(key, at: caret - 1, effectiveRange: nil) as? [Span]
        else { return [] }
        let after = caret < text.length ? text.attribute(key, at: caret, effectiveRange: nil) as? [Span] : nil
        return before.filter { span in
            span.kind != .code || after?.contains { $0 === span } == true
        }
    }

    // MARK: - Dress

    /// Over the plain dress `restyle` has just laid: fonts and lines.
    static func dress(_ text: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: text.length)
        for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle, .backgroundColor] {
            text.removeAttribute(key, range: all)
        }
        text.enumerateAttribute(key, in: all) { value, range, _ in
            guard let spans = value as? [Span],
                  var font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            else { return }
            let kinds = spans.map(\.kind)
            if kinds.contains(.code) {
                font = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                text.addAttribute(.backgroundColor, value: NSColor.quaternarySystemFill, range: range)
            }
            if kinds.contains(.bold) {
                font = NSFont(descriptor: font.fontDescriptor.addingAttributes(
                    [.traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.semibold]]
                ), size: font.pointSize) ?? font
            }
            if kinds.contains(.italic) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            text.addAttribute(.font, value: font, range: range)
            if kinds.contains(.highlight) {
                text.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.3), range: range)
            }
            if kinds.contains(.strike) {
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            if kinds.contains(.underline) {
                text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
    }
}

import AppKit
import CherryUI

/// Lists in the page body. The page stores markdown (`- item`, `1. item`,
/// `- [ ] item`); the editor shows a bullet or a checkbox in place of the
/// marker, as Notion does.
@MainActor
enum PageLists {
    static let bullet = "•  "
    static let bulletInset: CGFloat = 4.4
    /// Width of one level of nesting; shown as a tab, stored as two spaces.
    static let indentStep = Layout.paneTextStep

    /// The box standing for `- [ ] ` / `- [x] `.
    final class CheckAttachment: NSTextAttachment {
        let checked: Bool

        @MainActor
        init(checked: Bool) {
            self.checked = checked
            super.init(data: nil, ofType: nil)
            fit(indentStep)
        }

        /// How far its words stand; a note window has a step of its own.
        private var step: CGFloat = 0

        @MainActor
        func fit(_ step: CGFloat) {
            guard step != self.step else { return }
            self.step = step
            let checked = checked
            let size = Layout.checkboxSize
            // Drawn when shown, so it follows the light and dark themes.
            // As wide as the step to the words less the space after it: the
            // room is the box's own, so a caret on an empty line stands there.
            let font = NSFont.systemFont(ofSize: Typography.taskSize)
            let room = step - (" " as NSString).size(withAttributes: [.font: font]).width
            let drawn = NSImage(size: NSSize(width: room, height: size), flipped: false) { _ in
                let rect = NSRect(x: 0, y: 0, width: size, height: size)
                MainActor.assumeIsolated {
                    let path = TaskImages.continuous(rect.insetBy(dx: 0.75, dy: 0.75), Layout.checkboxRadius - 0.75)
                    path.lineWidth = Layout.checkboxBorderWidth
                    if checked {
                        Palette.checkboxOn.setFill()
                        TaskImages.continuous(rect, Layout.checkboxRadius).fill()
                        Palette.checkboxOnRim.setStroke()
                        path.stroke()
                        CheckboxView.drawTick(in: rect, flipped: false)
                    } else {
                        Palette.checkboxOffFill.setFill()
                        path.fill()
                        Palette.checkboxOffBorder.setStroke()
                        path.stroke()
                    }
                }
                return true
            }
            image = drawn
            // Centred on the capitals of the line.
            // The text rides 1 pt above the box's middle, as in the columns.
            bounds = CGRect(x: 0, y: -3, width: room, height: size)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }

    /// What a line is besides a list item; stored as its markdown prefix.
    enum Sign: CaseIterable {
        case subheading, divider

        var prefix: String {
            switch self {
            case .subheading: "## "
            case .divider: "---"
            }
        }
    }

    /// The unseen head of a subheading or divider line.
    final class SignAttachment: NSTextAttachment {
        let sign: Sign

        @MainActor
        init(_ sign: Sign) {
            self.sign = sign
            super.init(data: nil, ofType: nil)
            image = NSImage(size: NSSize(width: 1, height: 1))
            bounds = CGRect(x: 0, y: 0, width: 0.01, height: 0.01)
            allowsTextAttachmentView = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }

    static func signed(_ sign: Sign, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString(attachment: SignAttachment(sign))
        result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
        return result
    }

    struct Marker {
        /// Levels of nesting: the tabs in front.
        let indent: Int
        /// UTF-16 length of the tabs and the marker.
        let length: Int
        /// What Return starts the next item with; `nil` for a checkbox.
        let next: String?
        let checked: Bool?
        var sign: Sign?
    }

    /// The marker the line starting at `start` opens with.
    static func marker(_ text: NSAttributedString, at start: Int) -> Marker? {
        let ns = text.string as NSString
        var at = start
        while at < text.length, ns.character(at: at) == 9 { at += 1 }
        let indent = at - start
        guard at < text.length else { return nil }
        if let head = text.attribute(.attachment, at: at, effectiveRange: nil) as? SignAttachment {
            return Marker(indent: indent, length: indent + 1, next: nil, checked: nil, sign: head.sign)
        }
        if let box = text.attribute(.attachment, at: at, effectiveRange: nil) as? CheckAttachment {
            let spaced = at + 1 < text.length && ns.character(at: at + 1) == 32
            return Marker(indent: indent, length: indent + (spaced ? 2 : 1), next: nil, checked: box.checked)
        }
        let line = ns.substring(from: at)
        if line.hasPrefix(bullet) {
            return Marker(indent: indent, length: indent + bullet.utf16.count, next: bullet, checked: nil)
        }
        if let match = line.range(of: "^[0-9]+\\. ", options: .regularExpression),
           let number = Int(line[match].dropLast(2))
        {
            return Marker(indent: indent, length: indent + line[match].utf16.count, next: "\(number + 1). ", checked: nil)
        }
        return nil
    }

    /// Numbered items count per level, as in Notion: a nested list starts at
    /// 1, the outer one carries on after it. The first item of a top list
    /// keeps the number it was given. Returns where `caret` goes.
    @discardableResult
    static func renumber(_ text: NSMutableAttributedString, caret: Int) -> Int {
        var caret = caret
        var last: [Int: Int] = [:]
        var start = 0
        while start < text.length {
            if let marker = marker(text, at: start) {
                let level = marker.indent
                for deeper in last.keys where deeper > level { last[deeper] = nil }
                if let next = marker.next, next != bullet, let after = Int(next.dropLast(2)) {
                    let have = after - 1
                    let want = last[level].map { $0 + 1 } ?? (level == 0 ? have : 1)
                    last[level] = want
                    if want != have {
                        let range = NSRange(location: start + level, length: String(have).utf16.count)
                        let change = String(want).utf16.count - range.length
                        text.replaceCharacters(in: range, with: String(want))
                        if caret >= NSMaxRange(range) {
                            caret += change
                        } else if caret > range.location {
                            caret = range.location + String(want).utf16.count
                        }
                    }
                } else {
                    last[level] = nil
                }
            } else {
                last = [:]
            }
            let line = (text.string as NSString).lineRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(line)
        }
        return caret
    }

    static func box(checked: Bool, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString(attachment: CheckAttachment(checked: checked))
        result.append(NSAttributedString(string: " "))
        result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// Stored markdown as shown text.
    static func shown(_ markdown: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, line) in markdown.components(separatedBy: "\n").enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: attributes)) }
            var rest = line
            // Indented list items: two spaces a level.
            if let item = line.range(of: "^(  )+(?=(- |[0-9]+\\. ))", options: .regularExpression) {
                let levels = line[item].count / 2
                result.append(NSAttributedString(string: String(repeating: "\t", count: levels), attributes: attributes))
                rest = String(line[item.upperBound...])
            }
            if let sign = Sign.allCases.first(where: {
                $0 == .divider ? rest == $0.prefix : rest.hasPrefix($0.prefix)
            }) {
                result.append(signed(sign, attributes: attributes))
                rest = String(rest.dropFirst(sign.prefix.count))
            } else if let match = rest.range(of: "^- \\[[ xX]?\\]( |$)", options: .regularExpression) {
                result.append(box(checked: rest[match].lowercased().contains("x"), attributes: attributes))
                rest = String(rest[match.upperBound...])
            } else if rest.hasPrefix("- ") {
                rest = bullet + rest.dropFirst(2)
            }
            result.append(PageMarks.shown(rest, attributes: attributes))
        }
        PageLinks.form(result, attributes: attributes, caret: 0, all: true)
        return result
    }

    /// Shown text back as markdown.
    static func markdown(_ shown: NSAttributedString) -> String {
        let text = PageLinks.plain(shown)
        var lines: [String] = []
        var start = 0
        for line in text.string.components(separatedBy: "\n") {
            let length = line.utf16.count
            if let marker = marker(text, at: start) {
                let pad = String(repeating: "  ", count: marker.indent)
                let ns = text.attributedSubstring(from: NSRange(location: start, length: length))
                func words(from: Int) -> String {
                    PageMarks.markdown(ns.attributedSubstring(from: NSRange(
                        location: min(from, length), length: length - min(from, length)
                    )))
                }
                if let sign = marker.sign {
                    lines.append(pad + sign.prefix + words(from: marker.length))
                } else if let checked = marker.checked {
                    lines.append(pad + (checked ? "- [x] " : "- [ ] ") + words(from: marker.length))
                } else {
                    let body = words(from: marker.indent)
                    lines.append(pad + (body.hasPrefix(bullet) ? "- " + body.dropFirst(bullet.count) : body))
                }
            } else {
                lines.append(PageMarks.markdown(text.attributedSubstring(
                    from: NSRange(location: start, length: length)
                )))
            }
            start += length + 1
        }
        return lines.joined(separator: "\n")
    }
}

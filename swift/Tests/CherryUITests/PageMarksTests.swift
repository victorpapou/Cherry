import AppKit
import XCTest
@testable import CherryApp

@MainActor
final class PageMarksTests: XCTestCase {
    private func shown(_ markdown: String) -> NSAttributedString {
        PageLists.shown(markdown, attributes: PageBodyTextView.textAttributes)
    }

    func testMarksHideTheirSignsAndComeBackAsWritten() {
        let cases = [
            "**Bold** and __more__": "Bold and more",
            "*it* _it_ ~~no~~ ==yes== <u>under</u>": "it it no yes under",
            "`a * b **c**`": "a * b **c**",
            "***both*** and **a *b* c**": "both and a b c",
            "[words](https://example.com/a_b_c): text": "\u{FFFC}: text",
            "- [ ] **task**": "\u{FFFC} task",
            "## **Head**": "\u{FFFC}Head",
        ]
        for (markdown, words) in cases {
            XCTAssertEqual(shown(markdown).string, words, markdown)
            XCTAssertEqual(PageLists.markdown(shown(markdown)), markdown)
        }
    }

    func testSignsThatAreNotMarksStay() {
        for text in [
            "2*3*4", "snake_case_name", "a ** b ** c", "**", "**open", "****", "a == b",
            "\\*not\\*", "![a](/tmp/a_b.png)", "[x](not a link)", "x = **kwargs",
        ] {
            XCTAssertEqual(shown(text).string, text)
            XCTAssertEqual(PageLists.markdown(shown(text)), text)
        }
    }

    func testNamedLinkIsTheChipWithItsWords() throws {
        let text = "see **[my page](https://example.com/a)** now"
        let shown = shown(text)
        let chip = try XCTUnwrap(shown.attribute(.attachment, at: 4, effectiveRange: nil) as? PageLinks.Attachment)
        XCTAssertEqual(chip.name, "my page")
        XCTAssertEqual(PageLists.markdown(shown), text)
        let cell = PageMarks.shownLines("a https://example.com\n[b](https://example.com)", attributes: [:])
        XCTAssertEqual(PageLinks.chips(in: cell).count, 2)
        XCTAssertEqual(PageMarks.markdownLines(cell), "a https://example.com\n[b](https://example.com)")
    }

    func testBoldAddressKeepsItsSignsAsAChip() {
        let text = "**https://example.com/__x__** end"
        XCTAssertEqual(PageLists.markdown(shown(text)), text)
    }

    func testTypingTheClosingSignDresses() {
        func typed(_ text: String) -> String? {
            PageMarks.typed(NSAttributedString(string: text), attributes: [:])?.shown.string
        }
        XCTAssertEqual(typed("a **b c**"), "b c")
        XCTAssertEqual(typed("[n](https://example.com)"), "\u{FFFC}")
        XCTAssertNil(typed("**b c*"))
        XCTAssertNil(typed("2*3*"))
    }

    func testSpacesStayOutsideTheSigns() {
        let text = NSMutableAttributedString(attributedString: shown("**a**"))
        text.insert(NSAttributedString(string: " ", attributes: text.attributes(at: 0, effectiveRange: nil)), at: 1)
        XCTAssertEqual(PageMarks.markdown(text), "**a** ")
    }
}

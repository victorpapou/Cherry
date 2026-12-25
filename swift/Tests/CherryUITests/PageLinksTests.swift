import XCTest
@testable import CherryApp

@MainActor
final class PageLinksTests: XCTestCase {
    func testChipLosesNoAddress() {
        let source = "- [ ] ответить https://x.com/a/status/1\nсм. https://www.youtube.com/ и github.com/a тут"
        let shown = PageLists.shown(source, attributes: PageBodyTextView.textAttributes)
        XCTAssertEqual(PageLinks.chips(in: shown).count, 3)
        XCTAssertEqual(PageLists.markdown(shown), source)
    }

    func testLabelShowsLikesOrSiteName() {
        let x = URL(string: "https://x.com/a/status/1")!
        XCTAssertEqual(PageLinks.label(x, title: "Raksha T (@rakshaa_t)\n454 likes · 6 replies"), "Raksha T (@rakshaa_t)")
        XCTAssertEqual(PageLinks.label(URL(string: "https://www.youtube.com/watch?v=1")!, title: "Монтаж за час - YouTube"), "Монтаж за час")
        XCTAssertEqual(PageLinks.label(URL(string: "https://example.com/a")!, title: nil), "example.com/a")
    }
}

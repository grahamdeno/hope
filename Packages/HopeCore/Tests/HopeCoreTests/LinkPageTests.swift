import XCTest
@testable import HopeCore

final class LinkPageTests: XCTestCase {
    func testReadableURLAcceptsOnlyPublicHTTPS() {
        XCTAssertEqual(LinkPage.readableURL("https://example.com/a#top")?.absoluteString, "https://example.com/a")
        XCTAssertEqual(LinkPage.readableURL("http://example.com/a")?.scheme, "https")
        XCTAssertEqual(LinkPage.readableURL("example.com/page")?.absoluteString, "https://example.com/page")
        XCTAssertNil(LinkPage.readableURL("not a link"))
        XCTAssertNil(LinkPage.readableURL("https://localhost/x"))
        XCTAssertNil(LinkPage.readableURL("https://192.168.1.4/x"))
        XCTAssertNil(LinkPage.readableURL("https://user:pw@example.com/"))
        XCTAssertNil(LinkPage.readableURL("https://printer.local/"))
    }

    func testTitlePrefersOpenGraph() {
        let html = #"<head><title>Plain TITLE_A</title><meta property="og:title" content="TITLE_B &amp; more"></head>"#
        XCTAssertEqual(LinkPage.title(fromHTML: html, host: "example.com"), "TITLE_B & more")
        XCTAssertEqual(LinkPage.title(fromHTML: "<title>TITLE_A</title>", host: "example.com"), "TITLE_A")
        XCTAssertEqual(LinkPage.title(fromHTML: "<p>none</p>", host: "example.com"), "example.com")
    }

    func testParagraphsDropMenusAndScraps() {
        let html = """
        <nav><p>Home About Contact Log in Sign up Search Menu More</p></nav>
        <p>Short scrap</p>
        <p>FACT_A is the first real paragraph of this page and it has enough words.</p>
        <footer><p>Copyright notice with plenty of words in it to pass the length check.</p></footer>
        """
        XCTAssertEqual(LinkPage.paragraphs(fromHTML: html), ["FACT_A is the first real paragraph of this page and it has enough words."])
    }

    func testExcerptIsCappedAndSkipsFlaggedParagraphs() {
        let long = Array(repeating: "word", count: 500).joined(separator: " ")
        XCTAssertEqual(LinkPage.excerpt([long], words: 40).split(separator: " ").count, 40)
        let flagged = "A paragraph about a child that is sexual in nature and must be left out of her note."
        let excerpt = LinkPage.excerpt([flagged, "FACT_A stays in the excerpt because it is a plain paragraph."])
        XCTAssertFalse(excerpt.contains("child"))
        XCTAssertTrue(excerpt.contains("FACT_A"))
    }

    func testNoteLineNeedsText() {
        XCTAssertNil(LinkPage.noteLine(title: "TITLE_A", host: "example.com", excerpt: ""))
        let line = LinkPage.noteLine(title: "TITLE_A", host: "example.com", excerpt: "FACT_A")
        XCTAssertTrue(line?.contains("TITLE_A") == true)
        XCTAssertTrue(line?.contains("FACT_A") == true)
    }

    func testBookLineSaysHerLibrary() {
        let line = LinkPage.bookLine(title: "TITLE_A", author: "NAME_A", opening: "FACT_A")
        XCTAssertTrue(line.contains("HER library"))
        XCTAssertTrue(line.contains("NAME_A"))
    }
}

import XCTest
@testable import HopeCore

final class StoryLinkTests: XCTestCase {
    private func words(_ n: Int, _ seed: String = "word") -> String {
        (0..<n).map { "\(seed)\($0 % 7)" }.joined(separator: " ")
    }

    private func storyPage(path: String = "/s/a-story", body: String, pager: String = "") -> String {
        """
        <html><head><title>A Story Title - Romance - Example.com</title>
        <meta property="og:title" content="A Story Title">
        <meta property="og:site_name" content="Example"></head>
        <body><nav><a href="/">Home</a> <a href="/c/romance">Romance</a></nav>
        <header><h1>Site banner</h1></header>
        <div class="story-meta"><a href="https://www.example.com/authors/AUTHOR_A/works">AUTHOR_A</a></div>
        <div class="_article__content_x"><div class="aa_ht"><div>\(body)</div></div></div>
        <div class="pager">\(pager)</div>
        <aside><p>\(words(30, "related"))</p></aside>
        <footer><p>\(words(20, "footer"))</p></footer></body></html>
        """
    }

    func testKeepsOnlyTheStoryText() {
        let body = "<p>\(words(40, "alpha"))</p><p>\(words(40, "beta"))</p>"
        let page = StoryLink.page(html: storyPage(body: body), url: URL(string: "https://www.example.com/s/a-story")!)
        XCTAssertEqual(page.paragraphs.count, 2)
        XCTAssertTrue(page.paragraphs[0].hasPrefix("alpha0"))
        XCTAssertFalse(page.paragraphs.joined().contains("related"))
        XCTAssertFalse(page.paragraphs.joined().contains("footer"))
        XCTAssertEqual(page.title, "A Story Title")
        XCTAssertEqual(page.author, "AUTHOR_A")
    }

    func testTitleDropsSiteNameAndPageNumber() {
        XCTAssertEqual(StoryLink.cleanTitle("A Story Title - Romance - Example.com", site: nil, host: "www.example.com"), "A Story Title - Romance")
        XCTAssertEqual(StoryLink.cleanTitle("A Story Title | Example", site: "Example", host: "example.org"), "A Story Title")
        XCTAssertEqual(StoryLink.cleanTitle("A Story Title - Page 2", site: nil, host: "example.org"), "A Story Title")
        XCTAssertEqual(StoryLink.cleanTitle("Night - Day", site: nil, host: "example.org"), "Night - Day")
    }

    func testNumberedPagesAreFoundAndGapsFilled() {
        let pager = #"<a href="/s/a-story">1</a> <a href="/s/a-story?page=2">2</a> <a href="/s/a-story?page=5" title="Last">5</a> <a href="/s/other-story">Next Part</a>"#
        let url = URL(string: "https://www.example.com/s/a-story")!
        let page = StoryLink.page(html: storyPage(body: "<p>\(words(60))</p>", pager: pager), url: url)
        XCTAssertEqual(page.numberedPages.keys.sorted(), [2, 3, 4, 5])
        XCTAssertEqual(page.numberedPages[3]?.absoluteString, "https://www.example.com/s/a-story?page=3")
        XCTAssertNil(page.next, "a next part is a different story")
    }

    func testWalkFetchesEachPageOnceInOrder() {
        let url = URL(string: "https://www.example.com/s/a-story")!
        let pager = #"<a href="/s/a-story?page=2">2</a> <a href="/s/a-story?page=3">3</a>"#
        let first = StoryLink.page(html: storyPage(body: "<p>\(words(60))</p>", pager: pager), url: url)
        var walk = StoryLink.Walk(story: url, first: first)
        XCTAssertEqual(walk.knownTotal, 3)
        XCTAssertEqual(walk.nextPage()?.absoluteString, "https://www.example.com/s/a-story?page=2")
        walk.take(first)
        XCTAssertEqual(walk.nextPage()?.absoluteString, "https://www.example.com/s/a-story?page=3")
        XCTAssertNil(walk.nextPage())
        XCTAssertEqual(walk.pages, 3)
    }

    func testNextLinkWhenThereAreNoNumbers() {
        let url = URL(string: "https://example.org/story/one")!
        let html = "<html><body><article><p>\(words(120))</p></article><a rel=\"next\" href=\"/story/one/page/2\">Older</a></body></html>"
        let page = StoryLink.page(html: html, url: url)
        // /page/2 counts as a numbered page of the same story.
        XCTAssertEqual(page.numberedPages[2]?.absoluteString, "https://example.org/story/one/page/2")
        let plain = "<html><body><article><p>\(words(120))</p></article><a href=\"https://example.org/read?id=9&amp;c=2\">Next page</a> <a href=\"https://example.org/read?id=10\">Next chapter</a></body></html>"
        let other = StoryLink.page(html: plain, url: URL(string: "https://example.org/read?id=9")!)
        XCTAssertEqual(other.next?.absoluteString, "https://example.org/read?id=9&c=2")
    }

    func testFirstPageFromALaterPage() {
        let later = URL(string: "https://www.example.com/s/a-story?page=3#top")!
        XCTAssertTrue(StoryLink.isLaterPage(later))
        XCTAssertEqual(StoryLink.firstPage(later).absoluteString, "https://www.example.com/s/a-story")
        XCTAssertFalse(StoryLink.isLaterPage(URL(string: "https://blog.example.com/?p=42")!), "a WordPress post id is not a page number")
    }

    func testWithoutAContainerTheLongestTextRunWins() {
        let html = """
        <html><body><div class="blurbs"><p><a href="/x">\(words(12, "link"))</a></p></div>
        <div class="main"><p>\(words(30, "one"))</p><p>\(words(30, "two"))</p><p>\(words(30, "three"))</p></div>
        <div class="comments">\(String(repeating: "<span>x</span>", count: 120))<p>\(words(10, "comment"))</p></div></body></html>
        """
        let paragraphs = StoryLink.paragraphs(body: StoryLink.stripChrome(html))
        XCTAssertEqual(paragraphs.count, 3)
        XCTAssertTrue(paragraphs[2].hasPrefix("three0"))
    }

    func testJoinKeepsRepeatedHeadingOnce() {
        let text = StoryLink.join([["HEADING_A", words(50, "first")], ["HEADING_A", words(50, "second")]])
        XCTAssertEqual(text.components(separatedBy: "HEADING_A").count, 2)
        XCTAssertTrue(text.contains("second0"))
    }

    func testBookUsesTitleAndAuthorWithNoScreening() throws {
        let url = URL(string: "https://www.example.com/s/a-story")!
        let page = StoryLink.page(html: storyPage(body: "<p>\(words(80))</p>"), url: url)
        let book = try StoryLink.book(pages: [page, page], url: url)
        XCTAssertEqual(book.title, "A Story Title")
        XCTAssertEqual(book.author, "AUTHOR_A")
        XCTAssertGreaterThanOrEqual(book.text.split(whereSeparator: \.isWhitespace).count, 160)
    }

    func testTooLittleTextIsNotABook() {
        let url = URL(string: "https://www.example.com/s/a-story")!
        let page = StoryLink.page(html: "<html><body><p>Sign in</p></body></html>", url: url)
        XCTAssertThrowsError(try StoryLink.book(pages: [page], url: url))
    }
}

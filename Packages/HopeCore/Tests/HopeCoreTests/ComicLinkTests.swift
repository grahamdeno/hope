import XCTest
@testable import HopeCore

final class ComicLinkTests: XCTestCase {
    private let base = URL(string: "https://www.example.com/g/a-gallery/")!

    private func page(images: String, extra: String = "") -> String {
        """
        <html><head><title>Gallery Title - Example</title><meta property="og:site_name" content="Example">
        <meta name="keywords" content="TAG_A, TAG_B"></head><body>
        <header><img src="/static/logo.png"></header>
        <h1>Gallery Title</h1>
        <div class="tags"><a href="/tag/tag-a/">TAG_A</a></div>
        <div class="pages">\(images)</div>
        <div class="related"><img src="https://cdn.example.com/covers/other1.jpg"><img src="https://cdn.example.com/covers/other2.jpg"></div>
        \(extra)</body></html>
        """
    }

    func testPicksThePageSetInOrder() {
        let images = (1...5).map { #"<img data-src="https://cdn.example.com/g/123/\#($0).webp" src="data:image/gif;base64,AAAA">"# }.joined()
        let gallery = ComicLink.gallery(html: page(images: images), url: base)
        XCTAssertEqual(gallery.images.map(\.lastPathComponent), ["1.webp", "2.webp", "3.webp", "4.webp", "5.webp"])
        XCTAssertEqual(gallery.title, "Gallery Title")
        XCTAssertTrue(gallery.tags.contains("TAG_A"))
    }

    func testPrefersFullSizeLinksOverThumbnails() {
        let images = (1...4).map { #"<a href="https://cdn.example.com/full/\#($0).jpg"><img src="https://cdn.example.com/thumbs/\#($0)t.jpg"></a>"# }.joined()
        let gallery = ComicLink.gallery(html: page(images: images), url: base)
        XCTAssertEqual(gallery.images.first?.absoluteString, "https://cdn.example.com/full/1.jpg")
        XCTAssertEqual(gallery.images.count, 4)
    }

    func testSrcsetLargestAndHTTPUpgrade() {
        let tag = #"<img srcset="http://cdn.example.com/p/1-small.jpg 400w, http://cdn.example.com/p/1-big.jpg 1600w">"#
        XCTAssertEqual(ComicLink.shownImages(body: tag, base: base).first?.absoluteString, "https://cdn.example.com/p/1-big.jpg")
    }

    func testGalleryPagesAndJoin() {
        let extra = #"<a href="/g/a-gallery/?page=2">2</a> <a href="/g/a-gallery/?page=3">3</a>"#
        let images = (1...3).map { #"<img src="/i/\#($0).jpg">"# }.joined()
        let gallery = ComicLink.gallery(html: page(images: images, extra: extra), url: base)
        XCTAssertEqual(gallery.numberedPages.keys.sorted(), [2, 3])
        let a = (1...3).map { URL(string: "https://x.example/\($0).jpg")! }
        let b = (3...5).map { URL(string: "https://x.example/\($0).jpg")! }
        XCTAssertEqual(ComicLink.join([a, b]).count, 5)
    }

    func testRefusesGalleriesMarkedAsMinors() {
        XCTAssertTrue(ComicLink.refuses(title: "Gallery Title", tags: ["TAG_A", "Lolicon"]))
        XCTAssertTrue(ComicLink.refuses(title: "Gallery Title", tags: ["shota-comics"]))
        XCTAssertTrue(ComicLink.refuses(title: "Something underage", tags: []))
        XCTAssertTrue(ComicLink.refuses(title: "Gallery Title", tags: ["16yo"]))
        XCTAssertFalse(ComicLink.refuses(title: "Gallery Title", tags: ["TAG_A", "TAG_B", "milf", "office"]))
        XCTAssertFalse(ComicLink.refuses(title: "Lollipop Summer", tags: []))
    }

    func testComicVersusStory() {
        let gallery = ComicLink.Gallery(title: "", tags: [], images: (1...4).map { URL(string: "https://x.example/\($0).jpg")! },
                                        numberedPages: [:], next: nil)
        XCTAssertTrue(ComicLink.looksLikeComic(gallery, storyWords: 40))
        XCTAssertFalse(ComicLink.looksLikeComic(gallery, storyWords: 2000))
    }
}

import XCTest
@testable import HopeCore

/// A link to a GIF or a video must not come back as a still picture when the link (or the page, or the
/// post) has a GIF or video in it: the moving file goes first and the still only ever comes last.
/// Placeholder data only.
final class FoundMediaKindTests: XCTestCase {
    private func url(_ s: String) -> URL { URL(string: s)! }
    private let base = URL(string: "https://example.com/post/1")!

    private func chain(_ items: [FoundMedia.Item]) -> [FoundMedia.Item] {
        guard let first = items.first else { return [] }
        return [first] + first.alternatives
    }

    func testPageVideoBeatsItsPosterStill() {
        let html = """
        <meta property="og:image" content="https://cdn.example.com/poster.jpg">
        <meta property="og:video" content="https://cdn.example.com/clip.mp4">
        """
        let items = FoundMedia.items(html: html, base: base)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .video)
        XCTAssertEqual(items[0].url.absoluteString, "https://cdn.example.com/clip.mp4")
        // The still is only the last resort.
        XCTAssertEqual(chain(items).last?.kind, .image)
    }

    func testUnquotedTags() {
        let html = "<meta property=og:image content=https://cdn.example.com/a.jpg /><meta property=og:video content=https://cdn.example.com/a.mp4 />"
        let items = FoundMedia.items(html: html, base: base)
        XCTAssertEqual(items.first?.kind, .video)
        XCTAssertEqual(items.first?.url.absoluteString, "https://cdn.example.com/a.mp4")
        XCTAssertEqual(chain(items).last?.url.absoluteString, "https://cdn.example.com/a.jpg")
    }

    func testGIFSiteTags() {
        // A GIF site: a WebP first, then the GIF, the MP4, and a player page as the stream.
        let html = """
        <meta property="og:image" content="https://media.example.com/m/ID_A/anim.webp"/>
        <meta property="og:image:type" content="image/webp"/>
        <meta property="og:image" content="https://media.example.com/m/ID_A/anim.gif"/>
        <meta property="og:image:type" content="image/gif"/>
        <meta property="og:video" content="https://media.example.com/m/ID_A/anim.mp4"/>
        <meta property="og:video:type" content="video/mp4"/>
        <meta name="twitter:player:stream" content="https://example.com/embed/ID_A/iframe"/>
        """
        let all = chain(FoundMedia.items(html: html, base: base))
        XCTAssertEqual(all.map(\.kind), [.video, .gif, .image])
        XCTAssertEqual(all[1].url.lastPathComponent, "anim.gif")
        XCTAssertFalse(all.contains { $0.url.lastPathComponent == "iframe" })
    }

    func testWebMIsSkippedAndTypedStreamIsKept() {
        let html = """
        <meta class="dynamic" name="twitter:image" content="https://media.example.com/ID_B/a.gif">
        <meta class="dynamic" name="twitter:player:stream" content="https://media.example.com/ID_B/a.mp4">
        <meta class="dynamic" name="twitter:player:stream:content_type" content="video/mp4">
        <meta class="dynamic" property="og:video" content="https://media.example.com/ID_B/a.webm">
        <meta class="dynamic" property="og:video:type" content="video/webm">
        """
        let all = chain(FoundMedia.items(html: html, base: base))
        XCTAssertEqual(all.first?.kind, .video)
        XCTAssertEqual(all.first?.url.pathExtension, "mp4")
        XCTAssertFalse(all.contains { $0.url.pathExtension == "webm" })
        XCTAssertEqual(all.last?.kind, .gif)
    }

    func testExtensionlessVideoWithDeclaredMP4() {
        let html = """
        <meta property="og:image" content="https://cdn.example.com/image/still.jpg"/>
        <meta property="og:video:secure_url" content="https://api.example.com/v1/videos/ID_C/mp4"/>
        <meta property="og:video:type" content="video/mp4"/>
        """
        let items = FoundMedia.items(html: html, base: base)
        XCTAssertEqual(items.first?.kind, .video)
        XCTAssertEqual(items.first?.url.absoluteString, "https://api.example.com/v1/videos/ID_C/mp4")
    }

    func testVideoTagInThePage() {
        let html = """
        <meta property="og:image" content="/still.jpg">
        <video autoplay muted loop playsinline><source src="/media/clip.mp4" type="video/mp4"></video>
        """
        let items = FoundMedia.items(html: html, base: base)
        XCTAssertEqual(items.first?.kind, .video)
        XCTAssertEqual(items.first?.url.absoluteString, "https://example.com/media/clip.mp4")
    }

    func testGIFByDeclaredType() {
        let html = #"<meta property="og:image" content="https://cdn.example.com/i/ID_D"><meta property="og:image:type" content="image/gif">"#
        XCTAssertEqual(FoundMedia.items(html: html, base: base).first?.kind, .gif)
    }

    func testMetaRefresh() {
        let html = #"<meta id="redirect" http-equiv="refresh" content="0;url=https://example.com/gifs/ID_E"/>"#
        XCTAssertEqual(FoundMedia.metaRefresh(html: html, base: base)?.absoluteString, "https://example.com/gifs/ID_E")
        XCTAssertNil(FoundMedia.metaRefresh(html: #"<meta name="viewport" content="width=device-width">"#, base: base))
    }

    func testRedditGIFFallsBackToItsMP4NotAStill() {
        let gif = RedditLink.Media(url: url("https://i.redd.it/ID_F.gif"), kind: .gif, width: 0, height: 0, label: "GIF")
        let mp4 = RedditLink.Media(url: url("https://preview.redd.it/ID_F.gif?format=mp4&s=1"), kind: .video, width: 0, height: 0, label: "Video")
        let still = RedditLink.Media(url: url("https://preview.redd.it/ID_F.jpg?s=2"), kind: .image, width: 0, height: 0, label: "Image")
        let items = FoundMedia.items(reddit: [gif, mp4, still])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .gif)
        XCTAssertEqual(items[0].alternatives.map(\.kind), [.video, .image])
        XCTAssertTrue(items[0].alternatives[0].playsAsGIF)
    }

    func testRedditLinkPostPrefersThePagesVideo() {
        // Reddit only gave its preview still; the page the post links to has the clip.
        let still = FoundMedia.items(reddit: [RedditLink.Media(url: url("https://external-preview.redd.it/ID_G.jpg?s=1"), kind: .image,
                                                               width: 0, height: 0, label: "Image")])
        let page = [FoundMedia.Item(url: url("https://media.example.com/ID_G.mp4"), kind: .video, source: .web)]
        let picked = FoundMedia.preferAnimated(reddit: still, external: page)
        XCTAssertEqual(picked.count, 1)
        XCTAssertEqual(picked[0].kind, .video)
        XCTAssertEqual(picked[0].alternatives.last?.kind, .image)
        // Reddit's own GIF or video stays first.
        let video = FoundMedia.items(reddit: [RedditLink.Media(url: url("https://v.redd.it/ID_H/DASH_720.mp4"), kind: .video, width: 0, height: 0, label: "Video")])
        XCTAssertEqual(FoundMedia.preferAnimated(reddit: video, external: page), video)
        // A page with only a still changes nothing.
        let pageStill = [FoundMedia.Item(url: url("https://example.com/a.jpg"), kind: .image, source: .web)]
        XCTAssertEqual(FoundMedia.preferAnimated(reddit: still, external: pageStill), still)
    }

    func testRedditExternalLink() {
        func post(_ link: String, crosspost: String? = nil) -> Data {
            var data: [String: Any] = ["url_overridden_by_dest": link]
            if let crosspost { data["crosspost_parent_list"] = [["url": crosspost]] }
            let root: [Any] = [["data": ["children": [["data": data]]]]]
            return try! JSONSerialization.data(withJSONObject: root)
        }
        XCTAssertEqual(RedditLink.externalLink(json: post("https://www.redgifs.com/watch/idgood"))?.host, "www.redgifs.com")
        XCTAssertEqual(RedditLink.externalLink(json: post("http://i.imgur.com/ID_I.gifv"))?.scheme, "https")
        XCTAssertNil(RedditLink.externalLink(json: post("https://i.redd.it/ID_J.gif")))
        XCTAssertNil(RedditLink.externalLink(json: post("https://v.redd.it/ID_K")))
        XCTAssertNil(RedditLink.externalLink(json: post("https://example.com/a.jpg")))
        XCTAssertEqual(RedditLink.externalLink(json: post("https://www.reddit.com/r/SUB_A/comments/x", crosspost: "https://streamable.example.com/ID_L"))?.host,
                       "streamable.example.com")
    }

    func testRedGIFsLinks() {
        XCTAssertEqual(FoundMedia.redgifsID(url("https://www.redgifs.com/watch/placeholderclipname")), "placeholderclipname")
        XCTAssertEqual(FoundMedia.redgifsID(url("https://redgifs.com/ifr/PlaceholderClipName")), "placeholderclipname")
        XCTAssertEqual(FoundMedia.redgifsID(url("https://i.redgifs.com/i/placeholderclipname.jpg")), "placeholderclipname")
        XCTAssertNil(FoundMedia.redgifsID(url("https://www.redgifs.com/users/USER_A")))
        XCTAssertNil(FoundMedia.redgifsID(url("https://example.com/watch/placeholderclipname")))
        XCTAssertNotNil(FoundMedia.loneMediaLink("https://www.redgifs.com/watch/placeholderclipname"))
        XCTAssertEqual(FoundMedia.redgifsClipURL(id: "abc")?.absoluteString, "https://api.redgifs.com/v2/gifs/abc")
        XCTAssertEqual(FoundMedia.redgifsToken(json: Data(#"{"token":"TOKEN_A","addr":"x"}"#.utf8)), "TOKEN_A")
        XCTAssertNil(FoundMedia.redgifsToken(json: Data(#"{"error":"x"}"#.utf8)))

        let answer = #"{"gif":{"id":"placeholderclipname","width":640,"height":360,"urls":{"hd":"https://media.redgifs.com/PlaceholderClipName.mp4","sd":"https://media.redgifs.com/PlaceholderClipName-mobile.mp4","poster":"https://media.redgifs.com/PlaceholderClipName-poster.jpg"}}}"#
        let items = try! FoundMedia.items(redgifs: Data(answer.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .video)
        XCTAssertEqual(items[0].url.lastPathComponent, "PlaceholderClipName.mp4")
        XCTAssertEqual(items[0].alternatives.map(\.url.lastPathComponent), ["PlaceholderClipName-mobile.mp4"])
        XCTAssertFalse(([items[0]] + items[0].alternatives).contains { $0.kind == .image })
        let elsewhere = #"{"gif":{"urls":{"hd":"https://example.com/a.mp4"}}}"#
        XCTAssertThrowsError(try FoundMedia.items(redgifs: Data(elsewhere.utf8)))
    }

    func testRedditPreviewStillOfAGIF() {
        // A copied GIF link from Reddit: a still PNG frame of the GIF. The GIF itself goes first.
        let media = RedditLink.fileMedia(url("https://preview.redd.it/ID_M.gif?width=640&format=png8&s=1"))
        XCTAssertEqual(media.map(\.kind), [.gif, .image])
        XCTAssertEqual(media[0].url.absoluteString, "https://i.redd.it/ID_M.gif")
        let items = FoundMedia.items(reddit: media)
        XCTAssertEqual(items.first?.kind, .gif)
        XCTAssertEqual(items.first?.alternatives.map(\.kind), [.image])
        XCTAssertEqual(RedditLink.fileMedia(url("https://preview.redd.it/ID_M.gif?format=mp4&s=1")).map(\.kind), [.video])
        XCTAssertEqual(RedditLink.fileMedia(url("https://i.redd.it/ID_M.gif")).map(\.kind), [.gif])
        XCTAssertEqual(RedditLink.fileMedia(url("https://i.redd.it/ID_M.jpg")).map(\.kind), [.image])
    }

    func testImgurGIFVIsItsMP4() {
        let item = FoundMedia.directItem(url("https://i.imgur.com/AbC123x.gifv"))
        XCTAssertEqual(item?.kind, .video)
        XCTAssertEqual(item?.url.absoluteString, "https://i.imgur.com/AbC123x.mp4")
        XCTAssertNotNil(FoundMedia.loneMediaLink("https://i.imgur.com/AbC123x.gifv"))
        XCTAssertEqual(FoundMedia.directItem(url("https://example.com/a.gif"))?.kind, .gif)
        XCTAssertNil(FoundMedia.directItem(url("https://example.com/page")))
    }
}

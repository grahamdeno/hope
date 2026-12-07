import XCTest
@testable import HopeCore

/// Links he shares to Hope: site detection, X's embed token and answer, Reddit items and sound,
/// page tags, her lines and the Share extension's hand-off record. Placeholder data only.
final class FoundMediaTests: XCTestCase {
    private func url(_ s: String) -> URL { URL(string: s)! }

    func testSites() {
        XCTAssertEqual(FoundMedia.site(url("https://www.reddit.com/r/SUB_A/s/AbCdEf123")), .reddit)
        XCTAssertEqual(FoundMedia.site(url("https://v.redd.it/abc123")), .reddit)
        XCTAssertEqual(FoundMedia.site(url("https://x.com/USER_A/status/1628832338187636740")), .x(statusID: "1628832338187636740"))
        XCTAssertEqual(FoundMedia.site(url("https://twitter.com/USER_A/status/20/photo/1")), .x(statusID: "20"))
        XCTAssertEqual(FoundMedia.site(url("https://mobile.twitter.com/i/web/status/1234567890")), .x(statusID: "1234567890"))
        XCTAssertEqual(FoundMedia.site(url("https://x.com/USER_A")), .web)
        XCTAssertEqual(FoundMedia.site(url("https://example.com/page")), .web)
    }

    func testXTokenMatchesJavaScript() {
        // Expected values from Node: ((Number(id) / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, "")
        XCTAssertEqual(FoundMedia.xToken(id: "1628832338187636740"), "3y54libozsy")
        XCTAssertEqual(FoundMedia.xToken(id: "1851234567890123456"), "4hjtp3eejcq")
        XCTAssertEqual(FoundMedia.xToken(id: "1700000000000000000"), "44cpgxmyurn")
        XCTAssertEqual(FoundMedia.xToken(id: "20"), "6dq1a2xwd93")
        XCTAssertEqual(FoundMedia.xToken(id: "1234567890"), "6iio5bzbwyw")
        XCTAssertEqual(FoundMedia.radix36(1628832338187636740 / 1e15 * Double.pi), "3y5.4libozsy")
    }

    func testXSyndicationURL() throws {
        let u = try XCTUnwrap(FoundMedia.xSyndicationURL(id: "20"))
        XCTAssertEqual(u.host, "cdn.syndication.twimg.com")
        XCTAssertEqual(u.path, "/tweet-result")
        XCTAssertTrue(u.query?.contains("id=20") ?? false)
        XCTAssertTrue(u.query?.contains("token=6dq1a2xwd93") ?? false)
    }

    func testXItems() throws {
        let json = """
        {"__typename":"Tweet","mediaDetails":[
          {"type":"photo","media_url_https":"https://pbs.twimg.com/media/AAA.jpg","original_info":{"width":1200,"height":800}},
          {"type":"video","video_info":{"variants":[
            {"content_type":"application/x-mpegURL","url":"https://video.twimg.com/a.m3u8"},
            {"bitrate":256000,"content_type":"video/mp4","url":"https://video.twimg.com/low.mp4"},
            {"bitrate":2176000,"content_type":"video/mp4","url":"https://video.twimg.com/hd.mp4"},
            {"bitrate":10368000,"content_type":"video/mp4","url":"https://video.twimg.com/huge.mp4"}]}},
          {"type":"animated_gif","video_info":{"variants":[{"bitrate":0,"content_type":"video/mp4","url":"https://video.twimg.com/g.mp4"}]}}
        ]}
        """
        let items = try FoundMedia.items(xSyndication: Data(json.utf8))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].kind, .image)
        XCTAssertEqual(items[0].url.absoluteString, "https://pbs.twimg.com/media/AAA.jpg?name=large")
        XCTAssertEqual(items[1].kind, .video)
        XCTAssertEqual(items[1].url.absoluteString, "https://video.twimg.com/hd.mp4")
        XCTAssertFalse(items[1].playsAsGIF)
        XCTAssertTrue(items[2].playsAsGIF)
    }

    func testXQuotedAndFailures() throws {
        let quoted = #"{"__typename":"Tweet","quoted_tweet":{"mediaDetails":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/B.png"}]}}"#
        XCTAssertEqual(try FoundMedia.items(xSyndication: Data(quoted.utf8)).count, 1)
        XCTAssertThrowsError(try FoundMedia.items(xSyndication: Data(#"{"__typename":"TweetTombstone"}"#.utf8))) {
            XCTAssertEqual($0 as? FoundMedia.Failure, .xUnavailable)
        }
        XCTAssertThrowsError(try FoundMedia.items(xSyndication: Data(#"{"__typename":"Tweet","text":"TEXT_A"}"#.utf8))) {
            XCTAssertEqual($0 as? FoundMedia.Failure, .xNoMedia)
        }
        XCTAssertThrowsError(try FoundMedia.items(xSyndication: Data("not json".utf8)))
    }

    func testRedditItemsAndSound() {
        let video = RedditLink.Media(url: url("https://v.redd.it/abc123/DASH_720.mp4?source=fallback"), kind: .video, width: 1280, height: 720, label: "Video")
        let image = RedditLink.Media(url: url("https://i.redd.it/xyz.jpg"), kind: .image, width: 0, height: 0, label: "Image")
        let items = FoundMedia.items(reddit: [video, image])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .video)
        XCTAssertFalse(items[0].playsAsGIF)
        XCTAssertEqual(items[0].audioCandidates.first?.absoluteString, "https://v.redd.it/abc123/DASH_AUDIO_128.mp4")
        XCTAssertEqual(items[0].audioCandidates.count, 4)

        let rendition = RedditLink.Media(url: url("https://preview.redd.it/q.gif?format=mp4&s=1"), kind: .video, width: 0, height: 0, label: "Video")
        let r = FoundMedia.items(reddit: [rendition])
        XCTAssertTrue(r[0].playsAsGIF)
        XCTAssertTrue(r[0].audioCandidates.isEmpty)

        let gallery = (1...6).map { RedditLink.Media(url: url("https://i.redd.it/g\($0).jpg"), kind: .image, width: 0, height: 0, label: "Item \($0) of 6") }
        XCTAssertEqual(FoundMedia.items(reddit: gallery).count, FoundMedia.maxItems)
    }

    func testPageTags() {
        let base = url("https://example.com/post/1")
        let html = """
        <html><head>
        <meta property="og:title" content="TITLE_A">
        <meta content="https://example.com/embed/player" property="og:video">
        <meta property="og:image" content="/img/a.jpg?x=1&amp;y=2">
        </head></html>
        """
        let items = FoundMedia.items(html: html, base: base)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .image)
        XCTAssertEqual(items[0].url.absoluteString, "https://example.com/img/a.jpg?x=1&y=2")

        let withVideo = #"<meta property='og:video:secure_url' content='https://cdn.example.com/v.mp4'><meta name="twitter:image" content="https://cdn.example.com/i.gif">"#
        let v = FoundMedia.items(html: withVideo, base: base)
        XCTAssertEqual(v.first?.kind, .video)
        XCTAssertEqual(v.first?.url.absoluteString, "https://cdn.example.com/v.mp4")
        XCTAssertTrue(FoundMedia.items(html: "<html>TEXT_A</html>", base: base).isEmpty)
        // Plain http is upgraded, other schemes are dropped.
        XCTAssertEqual(FoundMedia.items(html: #"<meta property="og:image" content="http://example.com/a.png">"#, base: base).first?.url.scheme, "https")
        XCTAssertTrue(FoundMedia.items(html: #"<meta property="og:image" content="data:image/png;base64,AAAA">"#, base: base).isEmpty)
    }

    func testLinksInText() {
        XCTAssertEqual(FoundMedia.firstLink(in: "  https://x.com/USER_A/status/20 ")?.absoluteString, "https://x.com/USER_A/status/20")
        XCTAssertEqual(FoundMedia.firstLink(in: "TEXT_A https://www.reddit.com/r/SUB_A/s/AbC TEXT_B")?.host, "www.reddit.com")
        XCTAssertNil(FoundMedia.firstLink(in: "TEXT_A"))
        XCTAssertNotNil(FoundMedia.loneMediaLink("https://www.reddit.com/r/SUB_A/comments/abc123/x/"))
        XCTAssertNotNil(FoundMedia.loneMediaLink("https://x.com/USER_A/status/20"))
        XCTAssertNotNil(FoundMedia.loneMediaLink("https://example.com/a.gif"))
        XCTAssertNil(FoundMedia.loneMediaLink("https://example.com/article"))
        XCTAssertNil(FoundMedia.loneMediaLink("look https://x.com/USER_A/status/20"))
        XCTAssertNil(FoundMedia.loneMediaLink("https://www.reddit.com/r/SUB_A/"))
    }

    func testLines() {
        XCTAssertTrue(FoundMediaLines.lines.contains("Look what I found!"))
        XCTAssertTrue(FoundMediaLines.lines.contains("I thought you'd like this!"))
        for line in FoundMediaLines.lines { XCTAssertLessThanOrEqual(line.count, 40, line) }
        let recent = Array(FoundMediaLines.lines.dropLast())
        XCTAssertEqual(FoundMediaLines.pick(avoiding: recent, random: 7), FoundMediaLines.lines.last)
        XCTAssertTrue(FoundMediaLines.lines.contains(FoundMediaLines.pick(avoiding: FoundMediaLines.lines, random: -3)))
        for kind in FoundMedia.Kind.allCases {
            XCTAssertTrue(FoundMediaLines.instruction(kind: kind).contains(FoundMediaLines.noun(kind)))
        }
    }

    func testShareInboxRecordFromTheExtension() throws {
        // Exactly what ShareExtension/ShareViewController.swift writes.
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","link":"https://x.com/USER_A/status/20","adultConfirmed":true,"createdAt":1700000000.5}"#
        let item = try XCTUnwrap(ShareInbox.decode(Data(json.utf8)))
        XCTAssertEqual(item.id, id)
        XCTAssertEqual(item.link, "https://x.com/USER_A/status/20")
        XCTAssertNil(item.file)
        XCTAssertTrue(item.adultConfirmed)
        let file = #"{"id":"\#(id.uuidString)","file":"\#(id.uuidString).mp4","adultConfirmed":true,"createdAt":1}"#
        XCTAssertEqual(ShareInbox.decode(Data(file.utf8))?.file, "\(id.uuidString).mp4")
        let escape = #"{"id":"\#(id.uuidString)","file":"../x","adultConfirmed":true,"createdAt":1}"#
        XCTAssertNil(ShareInbox.decode(Data(escape.utf8)))
        XCTAssertNil(item.story)
        XCTAssertFalse(item.isStory)
    }

    func testShareInboxStoryRecord() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","link":"https://www.example.com/s/a-story","story":true,"page":"\#(id.uuidString).html","adultConfirmed":true,"createdAt":1}"#
        let item = try XCTUnwrap(ShareInbox.decode(Data(json.utf8)))
        XCTAssertTrue(item.isStory)
        XCTAssertEqual(item.page, "\(id.uuidString).html")
        let escape = #"{"id":"\#(id.uuidString)","link":"https://www.example.com/s/a","story":true,"page":"../x.html","adultConfirmed":true,"createdAt":1}"#
        XCTAssertNil(ShareInbox.decode(Data(escape.utf8)))
    }
}

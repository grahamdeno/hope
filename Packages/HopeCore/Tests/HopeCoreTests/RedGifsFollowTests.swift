import XCTest
@testable import HopeCore

final class RedGifsFollowTests: XCTestCase {
    func testParsesProfileAndTagLinks() {
        XCTAssertEqual(RedGifsFollow.parse("https://www.redgifs.com/users/NAME_A", plain: .tag)?.kind, .creator)
        XCTAssertEqual(RedGifsFollow.parse("https://www.redgifs.com/users/NAME_A", plain: .tag)?.name, "name_a")
        XCTAssertEqual(RedGifsFollow.parse("redgifs.com/users/name_b?tab=gifs", plain: .tag)?.name, "name_b")
        let tag = RedGifsFollow.parse("https://www.redgifs.com/gifs/tag-word", plain: .creator)
        XCTAssertEqual(tag?.kind, .tag)
        XCTAssertEqual(tag?.name, "Tag Word")
        XCTAssertEqual(RedGifsFollow.parse("https://www.redgifs.com/browse?tags=Tag%20Word,Other", plain: .creator)?.name, "Tag Word")
        // Any other https link is a gallery page.
        XCTAssertEqual(RedGifsFollow.parse("https://example.com/users/name_a", plain: .creator)?.kind, .page)
        XCTAssertNil(RedGifsFollow.parse("http://example.com/gallery", plain: .creator))
    }

    func testParsesRedditSources() {
        XCTAssertEqual(RedGifsFollow.parse("https://www.reddit.com/r/Name_A/", plain: .creator)?.kind, .subreddit)
        XCTAssertEqual(RedGifsFollow.parse("https://www.reddit.com/r/Name_A/", plain: .creator)?.name, "Name_A")
        XCTAssertEqual(RedGifsFollow.parse("reddit.com/r/name_a/comments/abc123/title", plain: .creator)?.kind, .subreddit)
        XCTAssertEqual(RedGifsFollow.parse("https://old.reddit.com/user/name-b/submitted", plain: .creator)?.kind, .redditUser)
        XCTAssertEqual(RedGifsFollow.parse("https://www.reddit.com/u/name-b", plain: .creator)?.name, "name-b")
        XCTAssertEqual(RedGifsFollow.parse("r/name_a", plain: .creator)?.kind, .subreddit)
        XCTAssertEqual(RedGifsFollow.parse("/u/name_b", plain: .creator)?.kind, .redditUser)
        XCTAssertEqual(RedGifsFollow.parse("name_a", plain: .subreddit)?.kind, .subreddit)
        XCTAssertEqual(RedGifsFollow.parse("name_b", plain: .redditUser)?.kind, .redditUser)
        XCTAssertNil(RedGifsFollow.parse("bad name", plain: .subreddit))
        XCTAssertNil(RedGifsFollow.parse("https://www.reddit.com/", plain: .creator))
    }

    func testRedditAndPageSources() {
        let sub = RedGifsFollow.Source(kind: .subreddit, name: "name_a")
        XCTAssertEqual(sub.label, "r/name_a")
        XCTAssertEqual(sub.media, .photos)
        XCTAssertEqual(RedGifsFollow.listURLs(sub).first?.host, "www.reddit.com")
        XCTAssertEqual(RedGifsFollow.listURLs(sub).first?.path, "/r/name_a/new.json")
        let user = RedGifsFollow.Source(kind: .redditUser, name: "name_b")
        XCTAssertEqual(user.label, "u/name_b")
        XCTAssertEqual(RedGifsFollow.listURLs(user).first?.path, "/user/name_b/submitted.json")
        let page = RedGifsFollow.Source(kind: .page, name: "https://www.example.com/gallery/123")
        XCTAssertEqual(page.label, "example.com/gallery/123")
        XCTAssertEqual(RedGifsFollow.listURLs(page).first?.absoluteString, "https://www.example.com/gallery/123")
        XCTAssertTrue(page.sameAs(RedGifsFollow.Source(kind: .page, name: "https://example.com/gallery/123/")))
    }

    func testMediaChoice() {
        var creator = RedGifsFollow.Source(kind: .creator, name: "name_a")
        XCTAssertEqual(creator.media, .clips)
        XCTAssertEqual(RedGifsFollow.listURLs(creator).count, 1)
        creator.media = .photos
        XCTAssertEqual(query(RedGifsFollow.listURLs(creator).first)["type"], "i")
        creator.media = .both
        XCTAssertEqual(RedGifsFollow.listURLs(creator).count, 2)
        // A list saved before photos came in decodes as clips.
        let old = #"{"id":"00000000-0000-0000-0000-000000000001","kind":"tag","name":"Word","isOn":true,"maxPerDay":3}"#
        let decoded = try? JSONDecoder().decode(RedGifsFollow.Source.self, from: Data(old.utf8))
        XCTAssertEqual(decoded?.media, .clips)
    }

    func testPhotosInRedGifsAnswer() throws {
        let json = #"{"gifs":[{"id":"photoone","createDate":3000,"type":2,"tags":["Word"],"urls":{"hd":"https://media.redgifs.com/PhotoOne.jpg","sd":"https://media.redgifs.com/PhotoOne-mobile.jpg"}},{"id":"clipone","createDate":2000,"type":1,"urls":{"hd":"https://media.redgifs.com/ClipOne.mp4"}}]}"#
        let clips = try RedGifsFollow.clips(json: Data(json.utf8))
        XCTAssertEqual(clips.map(\.id), ["photoone", "clipone"])
        XCTAssertTrue(clips[0].isPhoto)
        XCTAssertEqual(clips[0].files.first?.url.lastPathComponent, "PhotoOne.jpg")
        XCTAssertEqual(clips[0].files.first?.alternatives.count, 1)
        XCTAssertFalse(clips[1].isPhoto)
        let now = Date(timeIntervalSince1970: 3100)
        var source = RedGifsFollow.Source(kind: .tag, name: "Word")
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 0, now: now).map(\.id), ["clipone"])
        source.media = .photos
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 0, now: now).map(\.id), ["photoone"])
        source.media = .both
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 0, now: now).count, 2)
    }

    func testRedditListing() throws {
        let json = #"""
        {"data":{"children":[
          {"kind":"t3","data":{"id":"aaa111","created_utc":2000,"title":"TITLE_A","subreddit":"name_a","url":"https://i.redd.it/one.jpg"}},
          {"kind":"t3","data":{"id":"bbb222","created_utc":3000,"title":"TITLE_B","subreddit":"name_a","is_gallery":true,
            "gallery_data":{"items":[{"media_id":"m1"},{"media_id":"m2"}]},
            "media_metadata":{"m1":{"status":"valid","s":{"u":"https://preview.redd.it/m1.jpg?width=100&s=x","x":100,"y":100}},
                              "m2":{"status":"valid","s":{"u":"https://preview.redd.it/m2.jpg?width=100&s=y","x":100,"y":100}}}}},
          {"kind":"t3","data":{"id":"ccc333","created_utc":2500,"title":"TITLE_C","secure_media":{"reddit_video":{"fallback_url":"https://v.redd.it/c/DASH_720.mp4"}}}},
          {"kind":"t3","data":{"id":"ddd444","created_utc":2600,"title":"text only"}}
        ]}}
        """#
        let photos = try RedGifsFollow.redditPhotos(json: Data(json.utf8))
        XCTAssertEqual(photos.map(\.id), ["rd-bbb222-0", "rd-bbb222-1", "rd-aaa111-0"])
        XCTAssertTrue(photos.allSatisfy(\.isPhoto))
        XCTAssertEqual(photos.last?.link?.host, "i.redd.it")
        XCTAssertThrowsError(try RedGifsFollow.redditPhotos(json: Data("nope".utf8)))
        XCTAssertEqual(RedGifsFollow.redditFailure(status: 403), .redditRefused)
        XCTAssertEqual(RedGifsFollow.redditFailure(status: 404), .redditNotFound)
        XCTAssertEqual(RedGifsFollow.redditFailure(status: 429), .redditBusy)
    }

    func testPagePhotos() {
        let html = """
        <html><head><title>TITLE_A</title></head><body>
        <img src="https://cdn.example.com/a/001.jpg"><img src="https://cdn.example.com/a/002.jpg">
        <img src="https://cdn.example.com/a/003.jpg"><img src="https://cdn.example.com/a/002.jpg">
        </body></html>
        """
        let photos = RedGifsFollow.pagePhotos(html: html, url: URL(string: "https://example.com/g/1")!)
        XCTAssertEqual(photos.count, 3)
        XCTAssertTrue(photos.allSatisfy { $0.id.hasPrefix("pg-") && $0.isPhoto })
        XCTAssertEqual(Set(photos.map(\.id)).count, 3)
    }

    func testMinorMarkedItemsAreSkipped() {
        let now = Date(timeIntervalSince1970: 10_000)
        let source = RedGifsFollow.Source(kind: .subreddit, name: "name_a")
        let file = FoundMedia.Item(url: URL(string: "https://i.redd.it/x.jpg")!, kind: .image, source: .reddit)
        let clips = [
            RedGifsFollow.Clip(id: "a", created: now, creator: nil, files: [file], title: "loli art"),
            RedGifsFollow.Clip(id: "b", created: now, creator: nil, files: [file], tags: ["shotacon"]),
            RedGifsFollow.Clip(id: "c", created: now, creator: nil, files: [file], title: "16yo"),
            RedGifsFollow.Clip(id: "d", created: now, creator: nil, files: [file], title: "TITLE_A", tags: ["name_a"]),
        ]
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 0, now: now).map(\.id), ["d"])
    }

    func testParsesTypedNames() {
        XCTAssertEqual(RedGifsFollow.parse("@Name_A", plain: .tag)?.kind, .creator)
        XCTAssertEqual(RedGifsFollow.parse("#word", plain: .creator)?.kind, .tag)
        XCTAssertEqual(RedGifsFollow.parse("  word two ", plain: .tag)?.name, "Word Two")
        XCTAssertEqual(RedGifsFollow.parse("name.a", plain: .creator)?.name, "name.a")
        XCTAssertNil(RedGifsFollow.parse("bad name!", plain: .creator))
        XCTAssertNil(RedGifsFollow.parse("", plain: .creator))
    }

    func testListURLs() {
        let creator = RedGifsFollow.Source(kind: .creator, name: "name_a")
        XCTAssertEqual(RedGifsFollow.listURL(creator)?.host, "api.redgifs.com")
        XCTAssertEqual(RedGifsFollow.listURL(creator)?.path, "/v2/users/name_a/search")
        XCTAssertEqual(query(RedGifsFollow.listURL(creator)), ["order": "recent", "count": "20", "page": "1"])
        let tag = RedGifsFollow.Source(kind: .tag, name: "Tag Word")
        let url = RedGifsFollow.listURL(tag)
        XCTAssertEqual(url?.path, "/v2/gifs/search")
        XCTAssertTrue(url?.absoluteString.contains("search_text=Tag%20Word") ?? false)
        XCTAssertEqual(query(url), ["search_text": "Tag Word", "order": "latest", "count": "20", "page": "1"])
        XCTAssertEqual(RedGifsFollow.watchURL(id: "abcdef").map { FoundLinkKey.key($0) }, "redgifs:abcdef")
    }

    private func query(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testClipsAnswer() throws {
        let json = #"{"page":1,"pages":3,"gifs":[{"id":"OlderClip","createDate":1000,"userName":"name_a"},{"id":"newerclip","createDate":2000},{"id":"bad id 1"}]}"#
        let clips = try RedGifsFollow.clips(json: Data(json.utf8))
        XCTAssertEqual(clips.map(\.id), ["newerclip", "olderclip"])
        XCTAssertEqual(clips.last?.creator, "name_a")
        XCTAssertThrowsError(try RedGifsFollow.clips(json: Data(#"{"error":{"code":"NotFound"}}"#.utf8)))
        XCTAssertThrowsError(try RedGifsFollow.clips(json: Data("nope".utf8)))
    }

    func testPickHonorsSeenAgeAndDailyMax() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let source = RedGifsFollow.Source(kind: .tag, name: "Word", maxPerDay: 2)
        let clips = [
            RedGifsFollow.Clip(id: "aaa", created: now.addingTimeInterval(-60), creator: nil),
            RedGifsFollow.Clip(id: "bbb", created: now.addingTimeInterval(-120), creator: nil),
            RedGifsFollow.Clip(id: "ccc", created: now.addingTimeInterval(-180), creator: nil),
            RedGifsFollow.Clip(id: "old", created: now.addingTimeInterval(-30 * 86_400), creator: nil),
        ]
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: ["aaa"], pulledToday: 0, now: now).map(\.id), ["bbb", "ccc"])
        XCTAssertEqual(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 1, now: now).map(\.id), ["aaa"])
        XCTAssertTrue(RedGifsFollow.pick(clips, source: source, seen: [], pulledToday: 2, now: now).isEmpty)
        XCTAssertTrue(RedGifsFollow.pick(clips, source: source, seen: ["aaa", "bbb", "ccc"], pulledToday: 0, now: now).isEmpty)
    }

    func testLimitsAndTiming() {
        XCTAssertEqual(RedGifsFollow.Source(kind: .tag, name: "Word", maxPerDay: 99).maxPerDay, 20)
        XCTAssertEqual(RedGifsFollow.Source(kind: .tag, name: "Word", maxPerDay: 0).maxPerDay, 1)
        let now = Date()
        XCTAssertTrue(RedGifsFollow.isDue(lastRun: nil, now: now))
        XCTAssertFalse(RedGifsFollow.isDue(lastRun: now.addingTimeInterval(-600), now: now))
        XCTAssertTrue(RedGifsFollow.isDue(lastRun: now.addingTimeInterval(-4 * 3_600), now: now))
        XCTAssertEqual(RedGifsFollow.trimmedSeen(Array(repeating: "x", count: 5_000)).count, RedGifsFollow.seenLimit)
        XCTAssertEqual(RedGifsFollow.Source(kind: .creator, name: "name_a").label, "@name_a")
        XCTAssertEqual(RedGifsFollow.Kind.typed, [.creator, .tag, .subreddit, .redditUser])
        XCTAssertTrue(RedGifsFollow.Source(kind: .tag, name: "Word").sameAs(RedGifsFollow.Source(kind: .tag, name: "word")))
    }
}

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
        XCTAssertNil(RedGifsFollow.parse("https://example.com/users/name_a", plain: .creator))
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
        XCTAssertTrue(RedGifsFollow.Source(kind: .tag, name: "Word").sameAs(RedGifsFollow.Source(kind: .tag, name: "word")))
    }
}
